package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.junit.jupiter.api.Test;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ModelMap;

import egovframework.com.cmm.ComDefaultVO;
import egovframework.com.cmm.ComOwnerScopeVO;
import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovCmmUseService;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.adb.service.AddressBookUser;
import egovframework.com.cop.adb.service.AddressBookUserVO;
import egovframework.com.cop.adb.service.AddressBookVO;
import egovframework.com.cop.adb.service.EgovAddressBookService;
import egovframework.com.cop.adb.web.EgovAddressBookController;
import egovframework.com.cop.smt.sdm.service.DeptSchdulManageVO;
import egovframework.com.cop.smt.sdm.service.EgovDeptSchdulManageService;
import egovframework.com.cop.smt.sdm.web.EgovDeptSchdulManageController;
import egovframework.com.uss.ion.ctn.service.CtsnnManageVO;
import egovframework.com.uss.ion.ctn.service.EgovCtsnnManageService;
import egovframework.com.uss.ion.ctn.web.EgovCtsnnManageController;
import egovframework.com.uss.ion.rwd.service.EgovRwardManageService;
import egovframework.com.uss.ion.rwd.service.RwardManageVO;
import egovframework.com.uss.ion.rwd.web.EgovRwardManageController;
import egovframework.com.uss.olp.qrm.service.EgovQustnrRespondManageService;
import egovframework.com.uss.olp.qrm.service.QustnrRespondManageVO;
import egovframework.com.uss.olp.qrm.web.EgovQustnrRespondManageController;
import egovframework.com.test.EgovTestValidators;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639 유사) 회귀 테스트 3.
 *
 * <p>부서일정·경조·포상·설문 응답자·주소록 구성원 목록의 컨트롤러가 조회 범위를 로그인 정보로만 정하는지 확인한다.
 * 요청에 adminAt=Y 나 다른 사람의 ID 를 실어 보내도 서비스에는 로그인 사용자의 범위가 넘어가야 한다.</p>
 */
class OwnListScopeControllerTest {

	private static final String ME = "USRCNFRM_ME000000001";
	private static final String MY_ID = "myLoginId";
	private static final String MY_DEPT = "ORGNZT_MYDEPT0000001";
	private static final String VICTIM = "USRCNFRM_VICTIM00001";

	/** 서비스 호출 기록: 메서드 이름 → 인자 목록 */
	private final List<Object[]> calls = new ArrayList<>();
	private final Map<String, Object> returns = new HashMap<>();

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

	private Object[] argsOf(String methodName) {
		for (Object[] call : calls) {
			if (methodName.equals(call[0])) {
				return (Object[]) call[1];
			}
		}
		return null;
	}

	private List<Object[]> allArgsOf(String methodName) {
		List<Object[]> found = new ArrayList<>();
		for (Object[] call : calls) {
			if (methodName.equals(call[0])) {
				found.add((Object[]) call[1]);
			}
		}
		return found;
	}

	private static void login(boolean authenticated, String... authorities) {
		LoginVO login = new LoginVO();
		login.setUniqId(ME);
		login.setId(MY_ID);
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

	private <C> C wire(C controller, String serviceField, Class<?> serviceType) {
		ReflectionTestUtils.setField(controller, serviceField, stub(serviceType));
		for (String[] optional : new String[][] { { "cmmUseService", EgovCmmUseService.class.getName() },
				{ "propertiesService", EgovPropertyService.class.getName() },
				{ "propertyService", EgovPropertyService.class.getName() } }) {
			try {
				ReflectionTestUtils.setField(controller, optional[0], stub(Class.forName(optional[1])));
			} catch (IllegalArgumentException | ClassNotFoundException e) {
				// 이 컨트롤러에 없는 필드
			}
		}
		try {
			ReflectionTestUtils.setField(controller, "egovMessageSource", new EgovMessageSource() {
				@Override
				public String getMessage(String code) {
					return code;
				}
			});
		} catch (IllegalArgumentException e) {
			// 이 컨트롤러에 없는 필드
		}
		return controller;
	}

	// ------------------------------------------------------------ 경조

	private CtsnnManageVO spoofedCtsnn() {
		CtsnnManageVO vo = new CtsnnManageVO();
		vo.setAdminAt("Y");
		vo.setScopeUniqId(VICTIM);
		return vo;
	}

	@Test
	void ctsnnListScopeComesFromLogin() throws Exception {
		EgovCtsnnManageController controller = wire(EgovTestValidators.noOp(new EgovCtsnnManageController()), "egovCtsnnManageService",
				EgovCtsnnManageService.class);

		login(true, "ROLE_USER");
		controller.selectCtsnnManageList(spoofedCtsnn(), new ModelMap());
		for (String method : new String[] { "selectCtsnnManageList", "selectCtsnnManageListTotCnt" }) {
			CtsnnManageVO passed = (CtsnnManageVO) argsOf(method)[0];
			assertEquals("N", passed.getAdminAt(), method);
			assertEquals(ME, passed.getScopeUniqId(), method);
		}

		calls.clear();
		login(true, "ROLE_ADMIN");
		controller.selectCtsnnManageList(spoofedCtsnn(), new ModelMap());
		assertEquals("Y", ((CtsnnManageVO) argsOf("selectCtsnnManageList")[0]).getAdminAt());

		calls.clear();
		login(false);
		assertThrows(RuntimeException.class, () -> controller.selectCtsnnManageList(spoofedCtsnn(), new ModelMap()));
		assertNull(argsOf("selectCtsnnManageList"), "비로그인이면 조회하지 않아야 한다.");
	}

	// ------------------------------------------------------------ 포상

	private RwardManageVO spoofedRward() {
		RwardManageVO vo = new RwardManageVO();
		vo.setAdminAt("Y");
		vo.setScopeUniqId(VICTIM);
		return vo;
	}

	@Test
	void rwardListScopeComesFromLogin() throws Exception {
		EgovRwardManageController controller = wire(EgovTestValidators.noOp(new EgovRwardManageController()), "egovRwardManageService",
				EgovRwardManageService.class);

		login(true, "ROLE_USER");
		controller.selectRwardManageList(spoofedRward(), new ModelMap());
		for (String method : new String[] { "selectRwardManageList", "selectRwardManageListTotCnt" }) {
			RwardManageVO passed = (RwardManageVO) argsOf(method)[0];
			assertEquals("N", passed.getAdminAt(), method);
			assertEquals(ME, passed.getScopeUniqId(), method);
		}

		calls.clear();
		login(true, "ROLE_ADMIN");
		controller.selectRwardManageList(spoofedRward(), new ModelMap());
		assertEquals("Y", ((RwardManageVO) argsOf("selectRwardManageList")[0]).getAdminAt());

		calls.clear();
		login(false);
		assertThrows(RuntimeException.class, () -> controller.selectRwardManageList(spoofedRward(), new ModelMap()));
		assertNull(argsOf("selectRwardManageList"), "비로그인이면 조회하지 않아야 한다.");
	}

	// ------------------------------------------------------------ 설문 응답자

	@Test
	void respondentListScopeComesFromLogin() throws Exception {
		EgovQustnrRespondManageController controller = wire(EgovTestValidators.noOp(new EgovQustnrRespondManageController()),
				"egovQustnrRespondManageService", EgovQustnrRespondManageService.class);
		Map<String, String> commandMap = new HashMap<>();
		commandMap.put("adminAt", "Y");
		commandMap.put("uniqId", VICTIM);

		login(true, "ROLE_USER");
		controller.egovQustnrRespondManageList(new ComDefaultVO(), commandMap, new QustnrRespondManageVO(), new ModelMap());
		for (String method : new String[] { "selectQustnrRespondManageList", "selectQustnrRespondManageListCnt" }) {
			ComOwnerScopeVO passed = (ComOwnerScopeVO) argsOf(method)[0];
			assertEquals("N", passed.getAdminAt(), method);
			assertEquals(ME, passed.getUniqId(), method);
		}

		calls.clear();
		login(true, "ROLE_ADMIN");
		controller.egovQustnrRespondManageList(new ComDefaultVO(), commandMap, new QustnrRespondManageVO(), new ModelMap());
		assertEquals("Y", ((ComOwnerScopeVO) argsOf("selectQustnrRespondManageList")[0]).getAdminAt());

		calls.clear();
		login(false);
		assertThrows(RuntimeException.class, () -> controller.egovQustnrRespondManageList(new ComDefaultVO(), commandMap,
				new QustnrRespondManageVO(), new ModelMap()));
		assertNull(argsOf("selectQustnrRespondManageList"), "비로그인이면 조회하지 않아야 한다.");
	}

	// ------------------------------------------------------------ 부서일정 월별

	private Map<String, String> spoofedMonthRequest() {
		Map<String, String> commandMap = new HashMap<>();
		commandMap.put("adminAt", "Y");
		commandMap.put("uniqId", VICTIM);
		commandMap.put("orgnztId", "ORGNZT_OTHERDEPT0001");
		return commandMap;
	}

	@Test
	@SuppressWarnings("unchecked")
	void deptScheduleMonthListScopeComesFromLogin() {
		EgovDeptSchdulManageController controller = wire(EgovTestValidators.noOp(new EgovDeptSchdulManageController()),
				"egovDeptSchdulManageService", EgovDeptSchdulManageService.class);

		login(true, "ROLE_USER");
		controller.egovDeptSchdulManageMonthList(new ComDefaultVO(), spoofedMonthRequest(), new DeptSchdulManageVO(),
				new ModelMap());
		Map<String, String> passed = (Map<String, String>) argsOf("selectDeptSchdulManageRetrieve")[0];
		assertEquals("N", passed.get("adminAt"));
		assertEquals(ME, passed.get("uniqId"));
		assertEquals(MY_DEPT, passed.get("orgnztId"));

		calls.clear();
		login(true, "ROLE_ADMIN");
		controller.egovDeptSchdulManageMonthList(new ComDefaultVO(), spoofedMonthRequest(), new DeptSchdulManageVO(),
				new ModelMap());
		assertEquals("Y", ((Map<String, String>) argsOf("selectDeptSchdulManageRetrieve")[0]).get("adminAt"));

		calls.clear();
		login(false);
		assertThrows(RuntimeException.class, () -> controller.egovDeptSchdulManageMonthList(new ComDefaultVO(),
				spoofedMonthRequest(), new DeptSchdulManageVO(), new ModelMap()));
		assertNull(argsOf("selectDeptSchdulManageRetrieve"), "비로그인이면 조회하지 않아야 한다.");
	}

	// ------------------------------------------------------------ 주소록 구성원

	private EgovAddressBookController addressBookController() {
		return wire(EgovTestValidators.noOp(new EgovAddressBookController()), "adbkService", EgovAddressBookService.class);
	}

	private AddressBookUserVO spoofedMemberSearch(String searchCnd) {
		AddressBookUserVO vo = new AddressBookUserVO();
		vo.setSearchCnd(searchCnd);
		vo.setAdminAt("Y");
		vo.setUniqId(VICTIM);
		vo.setOrgnztId("ORGNZT_OTHERDEPT0001");
		return vo;
	}

	@Test
	void memberPopupScopeComesFromLogin() {
		EgovAddressBookController controller = addressBookController();

		login(true, "ROLE_USER");
		controller.selectUserList(spoofedMemberSearch("0"), new HashMap<String, Object>(), new ModelMap());
		controller.selectUserList(spoofedMemberSearch("1"), new HashMap<String, Object>(), new ModelMap());
		for (String method : new String[] { "selectManList", "selectCardList" }) {
			AddressBookUserVO passed = (AddressBookUserVO) argsOf(method)[0];
			assertEquals("N", passed.getAdminAt(), method);
			assertEquals(ME, passed.getUniqId(), method);
			assertEquals(MY_DEPT, passed.getOrgnztId(), method);
		}

		calls.clear();
		login(false);
		assertThrows(RuntimeException.class,
				() -> controller.selectUserList(spoofedMemberSearch("0"), new HashMap<String, Object>(), new ModelMap()));
		assertNull(argsOf("selectManList"), "비로그인이면 조회하지 않아야 한다.");
	}

	@SuppressWarnings("unchecked")
	private Map<String, Object> scopeFor(String id) {
		for (Object[] args : allArgsOf("selectAdbkUser")) {
			if (args.length == 2 && id.equals(args[0])) {
				return (Map<String, Object>) args[1];
			}
		}
		return null;
	}

	private AddressBookVO savedBook(String wrterId) {
		AddressBookVO saved = new AddressBookVO();
		saved.setAdbkId("ADBK_000000000000001");
		saved.setWrterId(wrterId);
		AddressBookUser member = new AddressBookUser();
		member.setEmplyrId("SAVED1");
		member.setNcrdId("");
		saved.getAdbkMan().add(member);
		return saved;
	}

	@Test
	void membersLoadedByIdUseLoginScope() {
		EgovAddressBookController controller = addressBookController();
		AddressBookUserVO ids = new AddressBookUserVO();
		ids.setUserId("TEST1,NCRD_000000000000011,");

		login(true, "ROLE_USER");
		AddressBookVO adbkVO = new AddressBookVO();
		controller.addUser(adbkVO, ids, "regist", new ModelMap());

		for (String id : new String[] { "TEST1", "NCRD_000000000000011" }) {
			Map<String, Object> scope = scopeFor(id);
			assertEquals("N", scope.get("adminAt"), id);
			assertEquals("N", scope.get("cardAllAt"), id);
			assertEquals(ME, scope.get("uniqId"), id);
			assertEquals(MY_DEPT, scope.get("orgnztId"), id);
		}
		assertTrue(adbkVO.getAdbkMan().isEmpty(), "범위 밖이라 조회되지 않은 구성원은 화면에 싣지 않는다.");
		assertTrue(allArgsOf("selectAdbkUser").stream().allMatch(args -> args.length == 2), "범위 없는 조회를 쓰면 안 된다.");

		calls.clear();
		login(false);
		assertThrows(RuntimeException.class, () -> controller.addUser(new AddressBookVO(), ids, "regist", new ModelMap()));
		assertTrue(allArgsOf("selectAdbkUser").isEmpty(), "비로그인이면 조회하지 않아야 한다.");
	}

	@Test
	void savedMembersOfOwnBookCanBeReloadedButNotOfOthersBook() {
		EgovAddressBookController controller = addressBookController();
		AddressBookUserVO ids = new AddressBookUserVO();
		ids.setUserId("SAVED1,NEW1,");
		login(true, "ROLE_USER");

		// 본인 주소록: 이미 저장된 구성원은 범위와 관계없이 다시 불러온다
		returns.put("selectAdressBook", savedBook(MY_ID));
		AddressBookVO own = new AddressBookVO();
		own.setAdbkId("ADBK_000000000000001");
		controller.addUser(own, ids, "update", new ModelMap());
		assertEquals("Y", scopeFor("SAVED1").get("adminAt"));
		assertEquals("Y", scopeFor("SAVED1").get("cardAllAt"));
		assertEquals("N", scopeFor("NEW1").get("adminAt"), "새로 추가하는 구성원은 범위를 따른다.");

		// 남의 주소록 ID 를 실어 보내도 그 구성원을 불러올 수 없다
		calls.clear();
		returns.put("selectAdressBook", savedBook("someoneElse"));
		AddressBookVO others = new AddressBookVO();
		others.setAdbkId("ADBK_000000000000001");
		controller.addUser(others, ids, "update", new ModelMap());
		assertEquals("N", scopeFor("SAVED1").get("adminAt"));
		assertEquals("N", scopeFor("SAVED1").get("cardAllAt"));
	}
}
