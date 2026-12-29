package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.io.FileNotFoundException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.Lock;

import org.egovframe.rte.fdl.cryptography.EgovEnvCryptoService;
import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.psl.dataaccess.util.EgovMap;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.core.annotation.AnnotatedElementUtils;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ModelMap;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.RequireAdmin;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.service.EgovFileMngService;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.service.FileVO;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cmm.web.EgovFileMngController;
import egovframework.com.cop.smt.lsm.service.EgovLeaderSchdulService;
import egovframework.com.cop.smt.lsm.service.EmplyrVO;
import egovframework.com.cop.smt.lsm.service.LeaderSttusVO;
import egovframework.com.cop.smt.lsm.web.EgovLeaderSchdulController;
import egovframework.com.cop.smt.mrm.service.EgovMemoReprtService;
import egovframework.com.cop.smt.mrm.web.EgovMemoReprtController;
import egovframework.com.cop.smt.wmr.service.EgovWikMnthngReprtService;
import egovframework.com.cop.smt.wmr.web.EgovWikMnthngReprtController;
import egovframework.com.uss.olp.cns.service.impl.EgovCnsltManageServiceImpl;
import egovframework.com.uss.olp.qtm.service.QustnrTmplatManageVO;
import egovframework.com.uss.olp.qtm.web.EgovQustnrTmplatManageController;
import egovframework.com.uss.umt.service.EgovUserIdLock;
import egovframework.com.utl.wed.web.EgovWebEditorImageController;
import egovframework.com.test.EgovTestValidators;

/**
 * KISA 보안취약점 조치(유사 기능 추가 조치) 회귀 테스트.
 */
class Kve261214FollowUpTest {

	private static final String ME = "USRCNFRM_ME000000001";
	private static final String FILE_ID = "FILE_000000000000001";

	private final List<String> calls = new ArrayList<>();
	private final Map<String, Object> returns = new HashMap<>();

	@AfterEach
	void clearRequest() {
		RequestContextHolder.resetRequestAttributes();
	}

	@SuppressWarnings("unchecked")
	private <T> T stub(Class<T> type) {
		return (T) Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[] { type }, (proxy, method, args) -> {
			calls.add(method.getName());
			if (returns.containsKey(method.getName())) {
				return returns.get(method.getName());
			}
			Class<?> returnType = method.getReturnType();
			if (returnType == int.class || returnType == Integer.class) {
				return 10;
			}
			if (List.class.isAssignableFrom(returnType)) {
				return new ArrayList<Object>();
			}
			if (Map.class.isAssignableFrom(returnType)) {
				Map<String, Object> map = new HashMap<>();
				map.put("resultList", new ArrayList<Object>());
				map.put("resultCnt", "0");
				return map;
			}
			return returnType == String.class ? "" : null;
		});
	}

	/** userSe 가 null 이면 비로그인 */
	private static void login(String userSe, String... authorities) {
		LoginVO login = new LoginVO();
		login.setUniqId(ME);
		login.setId("myLoginId");
		login.setUserSe(userSe);
		boolean authenticated = userSe != null;
		List<String> roles = Arrays.asList(authorities);
		new EgovUserDetailsHelper().setEgovUserDetailsService(new EgovUserDetailsService() {
			@Override
			public Object getAuthenticatedUser() {
				return authenticated ? login : null;
			}

			@Override
			public List<String> getAuthorities() {
				return authenticated ? roles : Collections.<String>emptyList();
			}

			@Override
			public Boolean isAuthenticated() {
				return authenticated;
			}
		});
	}

	private static EgovEnvCryptoService fakeCrypto() {
		return (EgovEnvCryptoService) Proxy.newProxyInstance(EgovEnvCryptoService.class.getClassLoader(),
				new Class<?>[] { EgovEnvCryptoService.class }, (proxy, method, args) -> {
					if (method.getName().startsWith("encrypt")) {
						return "E:" + args[0];
					}
					if (method.getName().startsWith("decrypt")) {
						String value = String.valueOf(args[0]);
						return value.startsWith("E:") ? value.substring(2) : "";
					}
					return null;
				});
	}

	// ------------------------------------------------------------ 관리자 전용

	@Test
	void deptAndLdapHandlersRequireAdmin() throws Exception {
		String[][] handlers = {
				{ "uss.umt.web.EgovDeptManageController", "/uss/umt/dpt/selectDeptManageListView.do" },
				{ "uss.umt.web.EgovDeptManageController", "/uss/umt/dpt/selectDeptManageList.do" },
				{ "ext.ldapumt.web.EgovOrgManageLdapController", "/ext/ldapumt/dpt/getDeptManageSublist.do" },
				{ "ext.ldapumt.web.EgovOrgManageLdapController", "/ext/ldapumt/dpt/selectDeptManageTreeView.do" },
				{ "ext.ldapumt.web.EgovOrgManageLdapController", "/ext/ldapumt/dpt/selectDeptManageOrgChartView.do" }, };
		for (String[] handler : handlers) {
			Class<?> type = Class.forName("egovframework.com." + handler[0]);
			boolean found = false;
			for (Method method : type.getDeclaredMethods()) {
				RequestMapping mapping = AnnotatedElementUtils.findMergedAnnotation(method, RequestMapping.class);
				if (mapping == null) {
					continue;
				}
				List<String> paths = new ArrayList<>(Arrays.asList(mapping.value()));
				paths.addAll(Arrays.asList(mapping.path()));
				if (paths.contains(handler[1])) {
					found = true;
					assertTrue(method.isAnnotationPresent(RequireAdmin.class), handler[1] + " 은 관리자 전용이어야 한다.");
				}
			}
			assertTrue(found, handler[1] + " 핸들러를 찾지 못했다.");
		}
	}

	// ------------------------------------------------------------ 직원 정보: 업무사용자·관리자만

	@Test
	void employeeOrAdminRule() {
		login(null);
		assertFalse(EgovAuthorizationHelper.isEmployeeOrAdmin(), "비로그인");
		login("GNR", "ROLE_USER");
		assertFalse(EgovAuthorizationHelper.isEmployeeOrAdmin(), "일반회원");
		login("ENT", "ROLE_USER");
		assertFalse(EgovAuthorizationHelper.isEmployeeOrAdmin(), "기업회원");
		login("USR", "ROLE_USER");
		assertTrue(EgovAuthorizationHelper.isEmployeeOrAdmin(), "업무사용자");
		login("GNR", "ROLE_USER", "ROLE_ADMIN");
		assertTrue(EgovAuthorizationHelper.isEmployeeOrAdmin(), "관리자");
	}

	private EgovLeaderSchdulController leaderController() {
		EgovLeaderSchdulController controller = EgovTestValidators.noOp(new EgovLeaderSchdulController());
		ReflectionTestUtils.setField(controller, "leaderSchdulService", stub(EgovLeaderSchdulService.class));
		ReflectionTestUtils.setField(controller, "propertyService", stub(EgovPropertyService.class));
		return controller;
	}

	private EgovMemoReprtController memoController() {
		EgovMemoReprtController controller = EgovTestValidators.noOp(new EgovMemoReprtController());
		ReflectionTestUtils.setField(controller, "memoReprtService", stub(EgovMemoReprtService.class));
		ReflectionTestUtils.setField(controller, "propertyService", stub(EgovPropertyService.class));
		return controller;
	}

	private EgovWikMnthngReprtController wikController() {
		EgovWikMnthngReprtController controller = EgovTestValidators.noOp(new EgovWikMnthngReprtController());
		ReflectionTestUtils.setField(controller, "wikMnthngReprtService", stub(EgovWikMnthngReprtService.class));
		ReflectionTestUtils.setField(controller, "propertyService", stub(EgovPropertyService.class));
		return controller;
	}

	@Test
	void membersCannotOpenEmployeePickersOrLeaderStatus() {
		login("GNR", "ROLE_USER");
		assertThrows(EgovAccessDeniedException.class,
				() -> leaderController().selectEmplyrList(new EmplyrVO(), new ModelMap()));
		assertThrows(EgovAccessDeniedException.class,
				() -> leaderController().selectLeaderSttusList(new LeaderSttusVO(), new ModelMap()));
		assertThrows(EgovAccessDeniedException.class,
				() -> leaderController().selectLeaderSttusListView(new LeaderSttusVO(), new ModelMap()));
		assertTrue(calls.isEmpty(), "거부된 요청은 서비스를 호출하면 안 된다: " + calls);
	}

	/** 메모보고는 회원도 쓰므로 보고대상자 선택은 로그인만 확인하고, 목록에는 사번을 내보내지 않는다 */
	@Test
	void membersPickMemoReportrWithMinimalInfo() throws Exception {
		login(null);
		assertThrows(RuntimeException.class, () -> memoController()
				.selectReportrList(new egovframework.com.cop.smt.mrm.service.ReportrVO(), new ModelMap()));
		assertTrue(calls.isEmpty(), "비로그인 요청은 서비스를 호출하면 안 된다: " + calls);

		login("GNR", "ROLE_USER");
		memoController().selectReportrList(new egovframework.com.cop.smt.mrm.service.ReportrVO(), new ModelMap());
		assertTrue(calls.contains("selectReportrList"), "회원도 보고대상자를 고를 수 있다: " + calls);

		java.nio.file.Path main = java.nio.file.Paths.get("src/main");
		java.io.File[] mappers = main.resolve("resources/egovframework/mapper/com/cop/smt/mrm").toFile().listFiles();
		org.junit.jupiter.api.Assertions.assertEquals(8, mappers.length);
		for (java.io.File mapper : mappers) {
			String sql = new String(java.nio.file.Files.readAllBytes(mapper.toPath()), java.nio.charset.StandardCharsets.UTF_8);
			assertTrue(!sql.contains("EMPL_NO"), mapper.getName());
			// 목록·건수 조회와 저장 전 확인 조회 모두 관리자 권한 보유자로 좁힌다
			org.junit.jupiter.api.Assertions.assertEquals(3,
					sql.split("s.SCRTY_DTRMN_TRGET_ID = a.ESNTL_ID AND s.AUTHOR_CODE = 'ROLE_ADMIN'", -1).length - 1,
					mapper.getName());
		}
		String jsp = new String(java.nio.file.Files.readAllBytes(
				main.resolve("webapp/WEB-INF/jsp/egovframework/com/cop/smt/mrm/EgovReportrList.jsp")), java.nio.charset.StandardCharsets.UTF_8);
		assertTrue(!jsp.contains("result.emplNo"));
	}

	/** 주간월간보고도 메모보고와 같다: 회원이 보고대상자를 고를 수 있고, 목록·저장 모두 관리자만, 사번은 내보내지 않는다 */
	@Test
	void weeklyReportrFollowsMemoRule() throws Exception {
		login(null);
		assertThrows(RuntimeException.class, () -> wikController()
				.selectReportrList(new egovframework.com.cop.smt.wmr.service.ReportrVO(), new ModelMap()));
		assertTrue(calls.isEmpty(), calls.toString());

		login("GNR", "ROLE_USER");
		wikController().selectReportrList(new egovframework.com.cop.smt.wmr.service.ReportrVO(), new ModelMap());
		assertTrue(calls.contains("selectReportrList"), calls.toString());

		calls.clear();
		egovframework.com.cop.smt.wmr.service.WikMnthngReprtVO vo = new egovframework.com.cop.smt.wmr.service.WikMnthngReprtVO();
		vo.setReportrId("USRCNFRM_NOT_ADMIN");
		org.springframework.validation.BindingResult errors = new org.springframework.validation.BeanPropertyBindingResult(vo, "wikMnthngReprtVO");
		String view = wikController().insertWikMnthngReprt(new org.springframework.mock.web.MockMultipartHttpServletRequest(), vo, errors, new ModelMap());
		assertTrue(view.endsWith("EgovWikMnthngReprtRegist"), view);
		assertTrue(errors.hasFieldErrors("reportrNm") && !calls.contains("insertWikMnthngReprt"), calls.toString());

		java.nio.file.Path main = java.nio.file.Paths.get("src/main");
		java.io.File[] mappers = main.resolve("resources/egovframework/mapper/com/cop/smt/wmr").toFile().listFiles();
		org.junit.jupiter.api.Assertions.assertEquals(8, mappers.length);
		for (java.io.File mapper : mappers) {
			String sql = new String(java.nio.file.Files.readAllBytes(mapper.toPath()), java.nio.charset.StandardCharsets.UTF_8);
			assertTrue(!sql.contains("EMPL_NO"), mapper.getName());
			org.junit.jupiter.api.Assertions.assertEquals(3,
					sql.split("s.SCRTY_DTRMN_TRGET_ID = a.ESNTL_ID AND s.AUTHOR_CODE = 'ROLE_ADMIN'", -1).length - 1,
					mapper.getName());
		}
		String jsp = new String(java.nio.file.Files.readAllBytes(
				main.resolve("webapp/WEB-INF/jsp/egovframework/com/cop/smt/wmr/EgovReportrList.jsp")), java.nio.charset.StandardCharsets.UTF_8);
		assertTrue(!jsp.contains("result.emplNo"));
	}

	/** 개인일정을 삭제하면 원본 일정의 첨부(파일마다 + 첨부 그룹)도 함께 지운다 */
	@Test
	void deletingPersonalScheduleDeletesItsAttachments() throws Exception {
		login("GNR", "ROLE_USER");
		egovframework.com.cop.smt.sim.web.EgovIndvdlSchdulManageController controller = new egovframework.com.cop.smt.sim.web.EgovIndvdlSchdulManageController();
		ReflectionTestUtils.setField(controller, "egovIndvdlSchdulManageService",
				stub(egovframework.com.cop.smt.sim.service.EgovIndvdlSchdulManageService.class));
		ReflectionTestUtils.setField(controller, "fileMngService", stub(EgovFileMngService.class));

		egovframework.com.cop.smt.sim.service.IndvdlSchdulManageVO stored = new egovframework.com.cop.smt.sim.service.IndvdlSchdulManageVO();
		stored.setSchdulKindCode("2");
		stored.setFrstRegisterId(ME);
		stored.setAtchFileId("FILE_STORED");
		returns.put("selectIndvdlSchdulManageDetailVO", stored);
		List<egovframework.com.cmm.service.FileVO> files = new ArrayList<>();
		files.add(new egovframework.com.cmm.service.FileVO());
		files.add(new egovframework.com.cmm.service.FileVO());
		returns.put("selectFileInfs", files);

		egovframework.com.cop.smt.sim.service.IndvdlSchdulManageVO request = new egovframework.com.cop.smt.sim.service.IndvdlSchdulManageVO();
		request.setAtchFileId("FILE_OF_SOMEONE_ELSE");
		controller.egovIndvdlSchdulManageDelete(request, new ModelMap());
		assertTrue(calls.contains("deleteIndvdlSchdulManage") && calls.contains("deleteAllFileInf"), calls.toString());
		org.junit.jupiter.api.Assertions.assertEquals(2, java.util.Collections.frequency(calls, "deleteFileInf"), calls.toString());

		// 첨부가 없는 일정은 첨부 삭제를 부르지 않는다
		calls.clear();
		stored.setAtchFileId("");
		controller.egovIndvdlSchdulManageDelete(request, new ModelMap());
		assertTrue(calls.contains("deleteIndvdlSchdulManage") && !calls.contains("selectFileInfs")
				&& !calls.contains("deleteAllFileInf"), calls.toString());
	}

	/** 부서일정을 삭제하면 원본 일정의 첨부(파일마다 + 첨부 그룹)도 함께 지운다 */
	@Test
	void deletingDeptScheduleDeletesItsAttachments() throws Exception {
		login("USR", "ROLE_ADMIN");
		((LoginVO) EgovUserDetailsHelper.getAuthenticatedUser()).setOrgnztId("DEPT_MINE");
		egovframework.com.cop.smt.sdm.web.EgovDeptSchdulManageController controller = new egovframework.com.cop.smt.sdm.web.EgovDeptSchdulManageController();
		ReflectionTestUtils.setField(controller, "egovDeptSchdulManageService",
				stub(egovframework.com.cop.smt.sdm.service.EgovDeptSchdulManageService.class));
		ReflectionTestUtils.setField(controller, "fileMngService", stub(EgovFileMngService.class));

		egovframework.com.cop.smt.sdm.service.DeptSchdulManageVO stored = new egovframework.com.cop.smt.sdm.service.DeptSchdulManageVO();
		stored.setSchdulKindCode("1");
		stored.setSchdulDeptId("DEPT_MINE");
		stored.setAtchFileId("FILE_STORED");
		returns.put("selectDeptSchdulManageDetailVO", stored);
		List<egovframework.com.cmm.service.FileVO> files = new ArrayList<>();
		files.add(new egovframework.com.cmm.service.FileVO());
		files.add(new egovframework.com.cmm.service.FileVO());
		returns.put("selectFileInfs", files);

		egovframework.com.cop.smt.sdm.service.DeptSchdulManageVO request = new egovframework.com.cop.smt.sdm.service.DeptSchdulManageVO();
		request.setAtchFileId("FILE_OF_SOMEONE_ELSE");
		controller.egovDeptSchdulManageDelete(request);
		assertTrue(calls.contains("deleteDeptSchdulManage") && calls.contains("deleteAllFileInf"), calls.toString());
		org.junit.jupiter.api.Assertions.assertEquals(2, java.util.Collections.frequency(calls, "deleteFileInf"), calls.toString());

		// 다른 부서 일정은 삭제도 첨부 삭제도 하지 않는다
		calls.clear();
		stored.setSchdulDeptId("DEPT_OTHER");
		assertThrows(EgovAccessDeniedException.class, () -> controller.egovDeptSchdulManageDelete(request));
		assertTrue(!calls.contains("deleteDeptSchdulManage") && !calls.contains("deleteFileInf")
				&& !calls.contains("deleteAllFileInf"), calls.toString());
	}

	/** 저장·수정 때도 보고대상자가 관리자인지 확인한다(목록을 거치지 않은 요청값 차단) */
	@Test
	void memoReportrMustBeAdminOnSave() throws Exception {
		login("GNR", "ROLE_USER");
		egovframework.com.cop.smt.mrm.service.MemoReprtVO vo = new egovframework.com.cop.smt.mrm.service.MemoReprtVO();
		vo.setReportrId("USRCNFRM_NOT_ADMIN");
		org.springframework.validation.BindingResult errors = new org.springframework.validation.BeanPropertyBindingResult(vo, "memoReprtVO");
		// 관리자가 아니면(조회 결과 없음) 저장하지 않고 등록화면으로 돌려보낸다
		String view = memoController().insertMemoReprt(new org.springframework.mock.web.MockMultipartHttpServletRequest(), vo, errors, new ModelMap());
		assertTrue(view.endsWith("EgovMemoReprtRegist"), view);
		assertTrue(errors.hasFieldErrors("reportrNm"));
		assertTrue(calls.contains("selectReportrNm") && !calls.contains("insertMemoReprt"), calls.toString());

		// 수정: 보고대상자를 관리자가 아닌 사람으로 바꾸면 저장하지 않는다
		calls.clear();
		egovframework.com.cop.smt.mrm.service.MemoReprtVO stored = new egovframework.com.cop.smt.mrm.service.MemoReprtVO();
		stored.setFrstRegisterId(ME);
		stored.setReportrId("USRCNFRM_OLD");
		returns.put("selectMemoReprt", stored);
		errors = new org.springframework.validation.BeanPropertyBindingResult(vo, "memoReprtVO");
		view = memoController().updateMemoReprt(new org.springframework.mock.web.MockMultipartHttpServletRequest(), new HashMap<String, Object>(), vo, errors, new ModelMap());
		assertTrue(view.endsWith("EgovMemoReprtUpdt"), view);
		assertTrue(errors.hasFieldErrors("reportrNm") && !calls.contains("updateMemoReprt"), calls.toString());

		// 수정: 바꾸지 않은 기존 보고대상자는 다시 묻지 않고 저장한다
		calls.clear();
		vo.setReportrId("USRCNFRM_OLD");
		errors = new org.springframework.validation.BeanPropertyBindingResult(vo, "memoReprtVO");
		memoController().updateMemoReprt(new org.springframework.mock.web.MockMultipartHttpServletRequest(), new HashMap<String, Object>(), vo, errors, new ModelMap());
		assertTrue(!calls.contains("selectReportrNm") && calls.contains("updateMemoReprt"), calls.toString());

		// 관리자면 저장한다
		calls.clear();
		returns.put("selectReportrNm", "관리자");
		vo.setReportrId("USRCNFRM_ADMIN");
		errors = new org.springframework.validation.BeanPropertyBindingResult(vo, "memoReprtVO");
		memoController().insertMemoReprt(new org.springframework.mock.web.MockMultipartHttpServletRequest(), vo, errors, new ModelMap());
		assertTrue(calls.contains("insertMemoReprt"), calls.toString());

		for (java.io.File mapper : java.nio.file.Paths.get("src/main/resources/egovframework/mapper/com/cop/smt/mrm").toFile().listFiles()) {
			String sql = new String(java.nio.file.Files.readAllBytes(mapper.toPath()), java.nio.charset.StandardCharsets.UTF_8);
			assertTrue(sql.contains("id=\"selectReportrNm\""), mapper.getName());
		}
	}

	@Test
	void employeesCanOpenEmployeePickersAndLeaderStatus() throws Exception {
		login("USR", "ROLE_USER");
		leaderController().selectEmplyrList(new EmplyrVO(), new ModelMap());
		leaderController().selectLeaderSttusList(new LeaderSttusVO(), new ModelMap());
		leaderController().selectLeaderSttusListView(new LeaderSttusVO(), new ModelMap());
		memoController().selectReportrList(new egovframework.com.cop.smt.mrm.service.ReportrVO(), new ModelMap());
		wikController().selectReportrList(new egovframework.com.cop.smt.wmr.service.ReportrVO(), new ModelMap());
		assertTrue(calls.contains("selectEmplyrList") && calls.contains("selectLeaderSttusList")
				&& calls.contains("selectReportrList"), "업무사용자는 조회된다: " + calls);
	}

	// ------------------------------------------------------------ 첨부 목록 토큰

	private EgovFileMngController fileController() {
		EgovFileMngController controller = new EgovFileMngController();
		controller.setEgovEnvCryptoService(fakeCrypto());
		ReflectionTestUtils.setField(controller, "fileService", stub(EgovFileMngService.class));
		return controller;
	}

	private static Map<String, Object> listParams(String token) {
		Map<String, Object> params = new HashMap<>();
		params.put("param_atchFileId", token);
		return params;
	}

	@Test
	void fileListIsDeniedForTokenNotIssuedInThisSession() {
		login("USR", "ROLE_USER");
		EgovFileMngController controller = fileController();
		MockHttpServletRequest request = new MockHttpServletRequest();
		request.getSession();

		// 다른 세션에서 만들어졌거나 같은 키로 따로 만든 암호문
		assertThrows(EgovAccessDeniedException.class,
				() -> controller.selectFileInfs(new FileVO(), request, listParams("E:" + FILE_ID), new ModelMap()));
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectFileInfsForUpdate(new FileVO(),
				listParams("E:" + FILE_ID), request, new ModelMap()));
		assertFalse(calls.contains("selectFileInfs"), "허가가 없으면 첨부 목록을 조회하면 안 된다.");
	}

	@Test
	void fileListIsServedWhenPageIssuedTheToken() {
		login("USR", "ROLE_USER");
		EgovFileMngController controller = fileController();
		MockHttpServletRequest request = new MockHttpServletRequest();
		RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));

		// JSP 의 ${egovc:encrypt(...)} 와 같은 호출
		String token = EgovFileMngController.encrypt(FILE_ID);

		controller.selectFileInfs(new FileVO(), request, listParams(token), new ModelMap());
		controller.selectFileInfsForUpdate(new FileVO(), listParams(token), request, new ModelMap());
		assertEquals(2, Collections.frequency(calls, "selectFileInfs"));
	}

	@Test
	void fileListGrantBelongsToTheUserWhoGotIt() {
		EgovFileMngController controller = fileController();
		MockHttpServletRequest request = new MockHttpServletRequest();
		RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));

		// 비로그인 화면이 만든 토큰은 허가를 남기지 않는다
		login(null);
		String token = EgovFileMngController.encrypt(FILE_ID);
		login("USR", "ROLE_USER");
		assertThrows(EgovAccessDeniedException.class,
				() -> controller.selectFileInfs(new FileVO(), request, listParams(token), new ModelMap()));
	}

	// ------------------------------------------------------------ 에디터 이미지

	private EgovWebEditorImageController editorImageController(File root) {
		EgovWebEditorImageController controller = new EgovWebEditorImageController();
		ReflectionTestUtils.setField(controller, "cryptoService", fakeCrypto());
		ReflectionTestUtils.setField(controller, "uploadDir", root.getAbsolutePath());
		ReflectionTestUtils.setField(controller, "extWhiteList", ".png,.pdf");
		return controller;
	}

	private static MockHttpServletRequest imageSrcRequest(String physical) {
		MockHttpServletRequest request = new MockHttpServletRequest();
		request.setParameter("path", "E:sub");
		request.setParameter("physical", "E:" + physical);
		// 토큰에 실린 Content-Type 은 쓰지 않는다
		request.setParameter("contentType", "E:text/html");
		return request;
	}

	@Test
	void editorImageServesOnlyImageExtensions() throws Exception {
		login("GNR", "ROLE_USER");
		File root = Files.createTempDirectory("kve261214").toFile();
		File sub = new File(root, "sub");
		assertTrue(sub.mkdirs());
		Files.write(new File(sub, "a.png_upfile").toPath(), new byte[] { 1, 2, 3 });
		Files.write(new File(sub, "b.pdf_upfile").toPath(), new byte[] { 4, 5, 6 });
		EgovWebEditorImageController controller = editorImageController(root);

		MockHttpServletResponse response = new MockHttpServletResponse();
		controller.download(imageSrcRequest("a.png"), response);
		assertEquals(3, response.getContentAsByteArray().length);
		assertTrue(String.valueOf(response.getContentType()).startsWith("image/png"), response.getContentType());

		// 업로드 허용 확장자여도 이미지가 아니면 내려주지 않는다
		MockHttpServletResponse denied = new MockHttpServletResponse();
		assertThrows(FileNotFoundException.class, () -> controller.download(imageSrcRequest("b.pdf"), denied));
		assertEquals(0, denied.getContentAsByteArray().length);
	}

	// ------------------------------------------------------------ 설문 템플릿 이미지

	@Test
	void surveyTemplateImageRequiresLogin() {
		login(null);
		EgovQustnrTmplatManageController controller = EgovTestValidators.noOp(new EgovQustnrTmplatManageController());
		assertThrows(EgovAccessDeniedException.class, () -> controller.egovQustnrTmplatManageImg(
				new MockHttpServletRequest(), new MockHttpServletResponse(), new QustnrTmplatManageVO(),
				new HashMap<String, Object>()));
	}

	// ------------------------------------------------------------ 상담 목록

	@Test
	void consultListKeepsOnlyColumnsTheScreenUses() {
		EgovMap row = new EgovMap();
		for (String key : new String[] { "cnsltId", "cnsltSj", "inqireCo", "qnaProcessSttusCodeNm", "writngDe",
				"wrterNm", "cnsltCn", "writngPassword", "emailAdres", "endTelno", "endMbtlnum", "managtCn",
				"atchFileId", "frstRegisterId" }) {
			row.put(key, "x");
		}
		List<EgovMap> rows = new ArrayList<>();
		rows.add(row);

		ReflectionTestUtils.invokeMethod(EgovCnsltManageServiceImpl.class, "keepListColumns", rows);

		assertEquals(6, row.size(), String.valueOf(row.keySet()));
		assertFalse(row.containsKey("cnsltCn") || row.containsKey("writngPassword") || row.containsKey("emailAdres"));
	}

	// ------------------------------------------------------------ 아이디 잠금

	@Test
	void sameUserIdIsRegisteredOneAtATime() throws Exception {
		Lock held = EgovUserIdLock.acquire("NewUser");
		CountDownLatch acquired = new CountDownLatch(1);
		Thread other = new Thread(() -> {
			// 대소문자·공백만 다른 아이디도 같은 잠금
			Lock lock = EgovUserIdLock.acquire(" newuser ");
			acquired.countDown();
			lock.unlock();
		});
		other.start();
		try {
			assertFalse(acquired.await(300, TimeUnit.MILLISECONDS), "첫 등록이 끝나기 전에 같은 아이디의 등록이 진행되면 안 된다.");
		} finally {
			held.unlock();
		}
		assertTrue(acquired.await(5, TimeUnit.SECONDS), "첫 등록이 끝나면 다음 등록이 진행된다.");
		other.join(5000);
	}
}
