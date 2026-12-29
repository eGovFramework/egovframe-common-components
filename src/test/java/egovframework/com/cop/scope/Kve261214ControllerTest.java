package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.cryptography.EgovEnvCryptoService;
import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.core.annotation.AnnotatedElementUtils;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ExtendedModelMap;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BeanPropertyBindingResult;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.SessionVO;
import egovframework.com.cmm.annotation.RequireAdmin;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.service.EgovCmmUseService;
import egovframework.com.cmm.service.EgovFileMngService;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.service.FileVO;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cmm.web.EgovFileMngController;
import egovframework.com.cmm.web.EgovImageProcessController;
import egovframework.com.cop.bbs.service.BoardMasterVO;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.EgovArticleService;
import egovframework.com.cop.bbs.service.EgovBBSMasterService;
import egovframework.com.cop.bbs.web.EgovArticleController;
import egovframework.com.cop.com.service.EgovUserInfManageService;
import egovframework.com.cop.com.service.UserInfVO;
import egovframework.com.cop.com.web.EgovCopUserInfController;
import egovframework.com.cop.bbs.service.EgovBBSSatisfactionService;
import egovframework.com.cop.bbs.service.SatisfactionVO;
import egovframework.com.cop.stf.web.EgovBBSSatisfactionController;
import egovframework.com.uss.umt.service.EgovMberManageService;
import egovframework.com.uss.umt.service.EgovUserIdDuplicateException;
import egovframework.com.uss.umt.service.MberManageInsertVO;
import egovframework.com.uss.umt.service.MberManageVO;
import egovframework.com.uss.umt.service.impl.EgovMberManageServiceImpl;
import egovframework.com.uss.umt.service.impl.EmplyrManageDAO;
import egovframework.com.uss.umt.web.EgovMberManageController;
import egovframework.com.test.EgovTestValidators;

/**
 * KISA 보안취약점 조치(KVE-2026-3619, 3620, 3621, 3649, 3650) 회귀 테스트 - 컨트롤러·서비스.
 */
class Kve261214ControllerTest {

	private static final String ME = "USRCNFRM_ME000000001";
	private static final String MY_DEPT = "ORGNZT_MYDEPT0000001";
	private static final String VICTIM = "USRCNFRM_VICTIM00001";

	private final List<Object[]> calls = new ArrayList<>();
	private final Map<String, Object> returns = new HashMap<>();

	@AfterEach
	void clearRequest() {
		RequestContextHolder.resetRequestAttributes();
	}

	@SuppressWarnings("unchecked")
	private <T> T stub(Class<T> type) {
		return (T) Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[] { type }, (proxy, method, args) -> {
			calls.add(new Object[] { method.getName(), args });
			if (returns.containsKey(method.getName())) {
				return returns.get(method.getName());
			}
			Class<?> returnType = method.getReturnType();
			if (returnType == int.class || returnType == Integer.class) {
				return 10;
			}
			if (returnType == boolean.class || returnType == Boolean.class) {
				return false;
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

	private boolean called(String methodName) {
		for (Object[] call : calls) {
			if (methodName.equals(call[0])) {
				return true;
			}
		}
		return false;
	}

	private Object[] argsOf(String methodName) {
		for (Object[] call : calls) {
			if (methodName.equals(call[0])) {
				return (Object[]) call[1];
			}
		}
		return null;
	}

	private static void login(boolean authenticated, String... authorities) {
		LoginVO login = new LoginVO();
		login.setUniqId(ME);
		login.setId("myLoginId");
		login.setName("me");
		login.setOrgnztId(MY_DEPT);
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

	// ------------------------------------------------------------ KVE-2026-3620 및 유사: 관리자 전용 핸들러

	private static void assertRequireAdmin(String className, String url) throws Exception {
		Class<?> type = Class.forName("egovframework.com." + className);
		boolean found = false;
		for (Method method : type.getDeclaredMethods()) {
			RequestMapping mapping = AnnotatedElementUtils.findMergedAnnotation(method, RequestMapping.class);
			if (mapping == null) {
				continue;
			}
			List<String> paths = new ArrayList<>(Arrays.asList(mapping.value()));
			paths.addAll(Arrays.asList(mapping.path()));
			if (paths.contains(url)) {
				found = true;
				assertTrue(method.isAnnotationPresent(RequireAdmin.class) || type.isAnnotationPresent(RequireAdmin.class),
						url + " 은 관리자 전용이어야 한다.");
			}
		}
		assertTrue(found, url + " 핸들러를 찾지 못했다.");
	}

	@Test
	void adminOnlyHandlersRequireAdmin() throws Exception {
		String[][] handlers = {
				// 신고 건(KVE-2026-3620)
				{ "sts.bst.web.EgovBbsStatsController", "/sts/bst/selectBbsStats.do" },
				{ "sts.cst.web.EgovConectStatsController", "/sts/cst/selectConectStats.do" },
				{ "sts.sst.web.EgovScrinStatsController", "/sts/sst/selectScrinStats.do" },
				{ "sts.ust.web.EgovUserStatsController", "/sts/ust/selectUserStats.do" },
				// 유사 기능
				{ "sts.dst.web.EgovDtaUseStatsController", "/sts/dst/selectDtaUseStatsListView.do" },
				{ "sts.rst.web.EgovReprtStatsController", "/sts/rst/selectReprtStatsListView.do" },
				{ "uss.olp.mgt.web.EgovMeetingManageController", "/uss/olp/mgt/EgovMeetingManageLisEmpLyrPopup.do" },
				{ "uss.olp.mgt.web.EgovMeetingManageController", "/uss/olp/mgt/EgovMeetingManageLisAuthorGroupPopup.do" },
				{ "uss.ion.evt.web.EgovEventManageController", "/uss/ion/evt/EgovEventReqstAtdrnList.do" },
				{ "uss.ion.evt.web.EgovEventManageController", "/uss/ion/evt/EgovEventReqstManageList.do" },
				{ "uss.ion.ecc.web.EgovEventCmpgnController", "/uss/ion/ecc/selectTnextrlHrList.do" },
				{ "uat.uap.web.EgovLoginPolicyController", "/uat/uap/selectLoginPolicyList.do" },
				{ "uss.ion.uas.web.EgovUserAbsnceController", "/uss/ion/uas/selectUserAbsnceList.do" },
				{ "uss.cmt.web.EgovCmtManageController", "/uss/cmt/EgovCmtManageList.do" },
				{ "ssi.syi.iis.web.EgovCntcInsttController", "/ssi/syi/iis/getCntcInsttList.do" },
				{ "ssi.syi.ims.web.EgovCntcMessageController", "/ssi/syi/ims/getCntcMessageList.do" },
				{ "ssi.syi.ist.web.EgovCntcSttusController", "/ssi/syi/ist/getCntcSttusList.do" },
				{ "ssi.syi.sim.web.EgovSystemCntcController", "/ssi/syi/sim/getSystemCntcList.do" },
				{ "uss.ion.bnt.web.EgovBndtManageController", "/uss/ion/bnt/EgovBndtManageList.do" },
				{ "uss.ion.bnt.web.EgovBndtManageController", "/uss/ion/bnt/EgovBndtCeckManageList.do" }, };
		for (String[] handler : handlers) {
			assertRequireAdmin(handler[0], handler[1]);
		}
	}

	// ------------------------------------------------------------ KVE-2026-3619: 사용자 목록

	private EgovCopUserInfController userInfController(List<UserInfVO> rows) {
		EgovCopUserInfController controller = new EgovCopUserInfController();
		Map<String, Object> result = new HashMap<>();
		result.put("resultList", rows);
		result.put("resultCnt", String.valueOf(rows.size()));
		returns.put("selectUserList", result);
		ReflectionTestUtils.setField(controller, "userInfService", stub(EgovUserInfManageService.class));
		ReflectionTestUtils.setField(controller, "propertyService", stub(EgovPropertyService.class));
		return controller;
	}

	private static UserInfVO row() {
		UserInfVO row = new UserInfVO();
		row.setUniqId(VICTIM);
		row.setUserId("victim");
		row.setUserNm("피해자");
		row.setUserZip("12345");
		row.setUserAdres("서울시");
		row.setUserEmail("victim@example.com");
		return row;
	}

	@Test
	void userListScopeComesFromLoginNotFromRequest() {
		login(true, "ROLE_USER");
		UserInfVO row = row();
		EgovCopUserInfController controller = userInfController(new ArrayList<>(Arrays.asList(row)));

		UserInfVO request = new UserInfVO();
		request.setAdminAt("Y"); // 요청에 실어 보낸 값은 무시돼야 한다
		request.setScopeUniqId(VICTIM);
		request.setScopeOrgnztId("ORGNZT_OTHERDEPT0001");
		controller.selectUserList(request, new HashMap<String, Object>(), new ModelMap());

		UserInfVO passed = (UserInfVO) argsOf("selectUserList")[0];
		assertEquals("N", passed.getAdminAt());
		assertEquals(ME, passed.getScopeUniqId());
		assertEquals(MY_DEPT, passed.getScopeOrgnztId());
		assertEquals("", row.getUserAdres(), "일반 사용자에게 주소를 내려주면 안 된다.");
		assertEquals("", row.getUserEmail(), "일반 사용자에게 이메일을 내려주면 안 된다.");
		assertEquals("", row.getUserZip());
		assertEquals("피해자", row.getUserNm());
	}

	@Test
	void userListForAdminIsUnscoped() {
		login(true, "ROLE_ADMIN");
		UserInfVO row = row();
		EgovCopUserInfController controller = userInfController(new ArrayList<>(Arrays.asList(row)));
		controller.selectUserList(new UserInfVO(), new HashMap<String, Object>(), new ModelMap());

		assertEquals("Y", ((UserInfVO) argsOf("selectUserList")[0]).getAdminAt());
		assertEquals("victim@example.com", row.getUserEmail());
	}

	@Test
	void userListRequiresLogin() {
		login(false);
		EgovCopUserInfController controller = userInfController(new ArrayList<UserInfVO>());
		assertThrows(RuntimeException.class,
				() -> controller.selectUserList(new UserInfVO(), new HashMap<String, Object>(), new ModelMap()));
		assertFalse(called("selectUserList"));
	}

	// ------------------------------------------------------------ KVE-2026-3621: 이미지 조회

	private static EgovEnvCryptoService fakeCrypto() {
		return (EgovEnvCryptoService) Proxy.newProxyInstance(EgovEnvCryptoService.class.getClassLoader(),
				new Class<?>[] { EgovEnvCryptoService.class }, (proxy, method, args) -> {
					if ("encrypt".equals(method.getName())) {
						return "E:" + args[0];
					}
					if ("decrypt".equals(method.getName())) {
						return String.valueOf(args[0]).substring(2);
					}
					return null;
				});
	}

	private EgovImageProcessController imageController(String extsn) throws Exception {
		File image = File.createTempFile("kve3621", ".bin");
		image.deleteOnExit();
		Files.write(image.toPath(), new byte[] { 1, 2, 3 });
		FileVO stored = new FileVO();
		stored.setAtchFileId("FILE_000000000000001");
		stored.setFileSn("0");
		stored.setFileExtsn(extsn);
		stored.setFileStreCours(image.getParent());
		stored.setStreFileNm(image.getName());
		returns.put("selectFileInf", stored);

		EgovImageProcessController controller = new EgovImageProcessController();
		ReflectionTestUtils.setField(controller, "cryptoService", fakeCrypto());
		ReflectionTestUtils.setField(controller, "fileService", stub(EgovFileMngService.class));
		new EgovFileMngController().setEgovEnvCryptoService(fakeCrypto());
		return controller;
	}

	private Map<String, Object> imageParams(String token) {
		Map<String, Object> params = new HashMap<>();
		params.put("atchFileId", token);
		params.put("fileSn", "0");
		return params;
	}

	@Test
	void imageIsDeniedWithoutSessionGrantEvenWithValidToken() throws Exception {
		login(true, "ROLE_USER");
		EgovImageProcessController controller = imageController("png");
		MockHttpServletRequest request = new MockHttpServletRequest();
		String sessionId = request.getSession().getId();

		// 화면이 발급하지 않은, 같은 키로 만든 암호문(신고서의 전제: 키 유출 또는 암호화 오라클)
		String forged = java.util.Base64.getEncoder()
				.encodeToString(("E:" + sessionId + "|FILE_000000000000001").getBytes());

		assertThrows(EgovAccessDeniedException.class, () -> controller.getImageInf(new SessionVO(), new ModelMap(),
				imageParams(forged), request, new MockHttpServletResponse()));
		assertFalse(called("selectFileInf"), "허가가 없으면 파일 정보를 조회하면 안 된다.");
	}

	@Test
	void imageIsServedWhenPageIssuedTheToken() throws Exception {
		login(true, "ROLE_USER");
		EgovImageProcessController controller = imageController("png");
		MockHttpServletRequest request = new MockHttpServletRequest();
		RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));

		// JSP 의 ${egovc:encryptSession(...)} 와 같은 호출
		String token = EgovFileMngController.encryptSession("FILE_000000000000001", request.getSession().getId());

		MockHttpServletResponse response = new MockHttpServletResponse();
		controller.getImageInf(new SessionVO(), new ModelMap(), imageParams(token), request, response);
		assertEquals("image/png", response.getHeader("Content-Type"));
		assertEquals(3, response.getContentAsByteArray().length);
	}

	@Test
	void nonImageAttachmentIsNotServedByImageEndpoint() throws Exception {
		login(true, "ROLE_USER");
		EgovImageProcessController controller = imageController("hwp");
		MockHttpServletRequest request = new MockHttpServletRequest();
		RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));
		String token = EgovFileMngController.encryptSession("FILE_000000000000001", request.getSession().getId());

		MockHttpServletResponse response = new MockHttpServletResponse();
		assertThrows(EgovAccessDeniedException.class, () -> controller.getImageInf(new SessionVO(), new ModelMap(),
				imageParams(token), request, response));
		assertEquals(0, response.getContentAsByteArray().length);
	}

	@Test
	void tokenForAnonymousPageIssuesNoGrant() throws Exception {
		login(false);
		imageController("png");
		MockHttpServletRequest request = new MockHttpServletRequest();
		RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));
		assertNotNull(EgovFileMngController.encryptSession("FILE_000000000000001", request.getSession().getId()));
		assertNull(request.getSession().getAttribute("egovDownloadableAtchFileIds"));
	}

	// ------------------------------------------------------------ KVE-2026-3650: 방명록 목록

	@Test
	void guestListRejectsNonGuestBoard() {
		login(true, "ROLE_USER");
		BoardMasterVO normalBoard = new BoardMasterVO();
		normalBoard.setBbsId("BBSMSTR_000000000001");
		normalBoard.setBbsTyCode("BBST01");
		returns.put("selectBBSMasterInf", normalBoard);

		EgovArticleController controller = EgovTestValidators.noOp(new EgovArticleController());
		ReflectionTestUtils.setField(controller, "egovBBSMasterService", stub(EgovBBSMasterService.class));
		ReflectionTestUtils.setField(controller, "egovArticleService", stub(EgovArticleService.class));
		ReflectionTestUtils.setField(controller, "propertyService", stub(EgovPropertyService.class));

		BoardVO request = new BoardVO();
		request.setBbsId("BBSMSTR_000000000001");
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectGuestArticleList(request, new ModelMap()));
		assertFalse(called("selectGuestArticleList"), "일반 게시판의 글을 방명록 목록으로 조회하면 안 된다.");

		normalBoard.setBbsTyCode("BBST03");
		assertEquals("egovframework/com/cop/bbs/EgovGuestArticleList",
				controller.selectGuestArticleList(request, new ModelMap()));
		assertTrue(called("selectGuestArticleList"));
	}

	// ------------------------------------------------------------ KVE-2026-3650 유사: 만족도 단건 화면

	@Test
	void singleSatisfactionChecksParentArticleBeforeListing() {
		login(true, "ROLE_USER");
		BoardVO secretParent = new BoardVO();
		secretParent.setSecretAt("Y");
		secretParent.setFrstRegisterId(VICTIM);
		returns.put("selectArticleDetailNoCount", secretParent);

		EgovBBSSatisfactionController controller = EgovTestValidators.noOp(new EgovBBSSatisfactionController());
		ReflectionTestUtils.setField(controller, "bbsSatisfactionService", stub(EgovBBSSatisfactionService.class));
		ReflectionTestUtils.setField(controller, "egovArticleService", stub(EgovArticleService.class));
		ReflectionTestUtils.setField(controller, "propertyService", stub(EgovPropertyService.class));

		SatisfactionVO request = new SatisfactionVO();
		request.setBbsId("BBSMSTR_000000000001");
		request.setNttId(1L);
		request.setStsfdgNo("x");
		request.setType("body");
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectSingleSatisfaction(request, new ModelMap()));
		assertFalse(called("selectSatisfactionList"), "남의 비밀글에 달린 만족도 목록을 조회하면 안 된다.");

		// 삭제된(조회되지 않는) 글도 거부한다
		returns.put("selectArticleDetailNoCount", null);
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectSingleSatisfaction(request, new ModelMap()));
		assertFalse(called("selectSatisfactionList"));
	}

	// ------------------------------------------------------------ KVE-2026-3649: 아이디 중복

	@Test
	void signupWithUsedIdIsRejectedOnServer() throws Exception {
		login(false);
		returns.put("isUserIdInUse", true);
		EgovMberManageController controller = EgovTestValidators.noOp(new EgovMberManageController());
		ReflectionTestUtils.setField(controller, "mberManageService", stub(EgovMberManageService.class));
		ReflectionTestUtils.setField(controller, "cmmUseService", stub(EgovCmmUseService.class));

		MberManageInsertVO request = new MberManageInsertVO();
		request.setMberId("TEST1"); // 관리자(업무사용자)와 같은 아이디
		BeanPropertyBindingResult errors = new BeanPropertyBindingResult(request, "mberManageVO");

		String view = controller.sbscrbMber(request, errors, new ExtendedModelMap());

		assertEquals("egovframework/com/uss/umt/EgovMberSbscrb", view);
		assertTrue(errors.hasFieldErrors("mberId"));
		assertFalse(called("insertMber"), "이미 쓰이는 아이디로 가입 신청을 받으면 안 된다.");

		// 쓰이지 않는 아이디는 종전대로 등록된다
		calls.clear();
		returns.put("isUserIdInUse", false);
		BeanPropertyBindingResult noErrors = new BeanPropertyBindingResult(request, "mberManageVO");
		assertEquals("forward:/uat/uia/egovLoginUsr.do", controller.sbscrbMber(request, noErrors, new ExtendedModelMap()));
		assertTrue(called("insertMber"));
	}

	@Test
	void insertServiceRefusesUsedIdEvenIfControllerIsBypassed() {
		EgovMberManageServiceImpl service = new EgovMberManageServiceImpl();
		ReflectionTestUtils.setField(service, "emplyrManageDAO", new EmplyrManageDAO() {
			@Override
			public int checkIdDplct(String checkId) {
				return "TEST1".equals(checkId) ? 1 : 0;
			}
		});
		MberManageVO vo = new MberManageVO();
		vo.setMberId("TEST1");
		vo.setPassword("irrelevant");

		// 중복이면 ID 채번(idgenService, 주입하지 않음)에 닿기 전에 거부된다
		assertThrows(EgovUserIdDuplicateException.class, () -> service.insertMber(vo));
		assertTrue(service.isUserIdInUse(" "), "빈 아이디는 등록할 수 없다.");
		assertTrue(service.isUserIdInUse(null));
		assertFalse(service.isUserIdInUse("brandNewId"));
	}
}
