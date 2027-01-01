package egovframework.com.uss.umt.web;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.lang.reflect.Proxy;
import java.util.List;
import java.util.stream.Stream;

import org.egovframe.rte.fdl.security.userdetails.EgovUserDetails;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.security.core.session.SessionRegistryImpl;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ExtendedModelMap;
import org.springframework.validation.BeanPropertyBindingResult;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovAuthorityReloader;
import egovframework.com.cmm.util.EgovMemberAccess;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uss.umt.service.EgovEmplyrManageService;
import egovframework.com.uss.umt.service.EgovEntrprsManageService;
import egovframework.com.uss.umt.service.EgovMberManageService;
import egovframework.com.uss.umt.service.EmplyrManageVO;
import egovframework.com.uss.umt.service.EntrprsManageVO;
import egovframework.com.uss.umt.service.MberManageVO;

/** 회원 관리 화면에서 삭제하거나 승인을 취소한 회원의 로그인 세션만 만료되고 권한을 다시 읽는지 확인한다. */
class EgovMemberAccessTest {

	/** 관리자가 회원 상태를 수정하는 요청. 대상 회원의 고유ID 는 TARGET 이다. */
	@FunctionalInterface
	private interface StatusUpdate {
		void run(EgovMemberAccessTest test, String before, String after) throws Exception;
	}

	@FunctionalInterface
	private interface Deletion {
		void run(EgovMemberAccessTest test) throws Exception;
	}

	private final SessionRegistryImpl registry = new SessionRegistryImpl();
	private final EgovMemberAccess access = new EgovMemberAccess();
	private int reloads;
	private EgovUserDetailsService originalUserDetailsService;

	@BeforeEach
	void setUp() {
		ReflectionTestUtils.setField(access, "sessionRegistry", registry);
		ReflectionTestUtils.setField(access, "egovAuthorityReloader", new EgovAuthorityReloader() {
			@Override
			public void reload() {
				reloads++;
			}
		});
		originalUserDetailsService = new EgovUserDetailsHelper().getEgovUserDetailsService();
		new EgovUserDetailsHelper().setEgovUserDetailsService(new EgovUserDetailsService() {
			@Override
			public Object getAuthenticatedUser() {
				LoginVO admin = new LoginVO();
				admin.setUniqId("ADMIN");
				return admin;
			}

			@Override
			public List<String> getAuthorities() {
				return List.of("ROLE_ADMIN");
			}

			@Override
			public Boolean isAuthenticated() {
				return Boolean.TRUE;
			}
		});
		login("pc", "GNRtarget", "TARGET");
		login("mobile", "GNRtarget", "TARGET");
		login("other", "GNRother", "OTHER");
	}

	@AfterEach
	void restoreUserDetailsService() {
		new EgovUserDetailsHelper().setEgovUserDetailsService(originalUserDetailsService);
	}

	static Stream<Arguments> deletions() {
		return Stream.of(
				Arguments.of("업무사용자", (Deletion) t -> t.emplyr(null).deleteUser("USR03:TARGET", null, new ExtendedModelMap())),
				Arguments.of("일반회원", (Deletion) t -> t.mber(null)
						.deleteMber("USR01:TARGET", null, loggedInRequest(), new ExtendedModelMap())),
				Arguments.of("기업회원", (Deletion) t -> t.entrprs(null)
						.deleteEntrprsMber("USR02:TARGET", null, loggedInRequest(), new ExtendedModelMap())));
	}

	static Stream<Arguments> statusUpdates() {
		return Stream.of(
				Arguments.of("업무사용자", (StatusUpdate) (t, before, after) -> {
					EmplyrManageVO submitted = emplyrVO(after);
					t.emplyr(emplyrVO(before)).updateUser(submitted, new BeanPropertyBindingResult(submitted, "emplyrManageVO"),
							new ExtendedModelMap());
				}),
				Arguments.of("일반회원", (StatusUpdate) (t, before, after) -> {
					MberManageVO submitted = mberVO(after);
					t.mber(mberVO(before)).updateMber(submitted, new BeanPropertyBindingResult(submitted, "mberManageVO"),
							new ExtendedModelMap());
				}),
				Arguments.of("기업회원", (StatusUpdate) (t, before, after) -> {
					EntrprsManageVO submitted = entrprsVO(after);
					t.entrprs(entrprsVO(before)).updateEntrprsMber(submitted,
							new BeanPropertyBindingResult(submitted, "entrprsManageVO"), new ExtendedModelMap());
				}));
	}

	@ParameterizedTest(name = "{0}")
	@MethodSource("deletions")
	void deletedMemberLosesAccess(String name, Deletion deletion) throws Exception {
		deletion.run(this);

		assertExpired(true, "pc", "mobile");
		assertExpired(false, "other");
		assertEquals(1, reloads);
	}

	@ParameterizedTest(name = "{0}")
	@MethodSource("statusUpdates")
	void memberWithoutApprovalLosesAccess(String name, StatusUpdate update) throws Exception {
		update.run(this, "P", "D");

		assertExpired(true, "pc", "mobile");
		assertExpired(false, "other");
		assertEquals(1, reloads);
	}

	/** 세션 인증은 승인된 회원의 권한만 읽으므로, 승인할 때도 다시 읽어야 로그인한 회원이 권한을 쓸 수 있다. */
	@ParameterizedTest(name = "{0}")
	@MethodSource("statusUpdates")
	void approvingMemberReloadsAuthorities(String name, StatusUpdate update) throws Exception {
		update.run(this, "A", "P");

		assertExpired(false, "pc", "mobile", "other");
		assertEquals(1, reloads);
	}

	@ParameterizedTest(name = "{0}")
	@MethodSource("statusUpdates")
	void updateWithoutStatusChangeKeepsSessions(String name, StatusUpdate update) throws Exception {
		update.run(this, "P", "P");

		assertExpired(false, "pc", "mobile", "other");
		assertEquals(0, reloads);
	}

	@Test
	void expiresEveryMemberInDeletedList() throws Exception {
		login("second", "USRsecond", "SECOND");

		access.deleted("USR01:TARGET,USR03:SECOND");

		assertExpired(true, "pc", "mobile", "second");
		assertExpired(false, "other");
	}

	/** 세션 목록은 로그인 ID 로 묶이므로, 삭제한 회원의 만료된 세션이 남아 있어도 같은 ID 의 새 회원을 구분해야 한다. */
	@Test
	void distinguishesMemberWhoReusesDeletedId() throws Exception {
		access.deleted("USR01:TARGET");
		login("new", "GNRtarget", "NEW");

		access.deleted("USR01:TARGET");
		assertExpired(false, "new");

		access.deleted("USR01:NEW");
		assertExpired(true, "new");
	}

	private EgovEmplyrManageController emplyr(EmplyrManageVO current) {
		return connect(new EgovEmplyrManageController(), "emplyrManageService", EgovEmplyrManageService.class, current);
	}

	private EgovMberManageController mber(MberManageVO current) {
		return connect(new EgovMberManageController(), "mberManageService", EgovMberManageService.class, current);
	}

	private EgovEntrprsManageController entrprs(EntrprsManageVO current) {
		return connect(new EgovEntrprsManageController(), "entrprsManageService", EgovEntrprsManageService.class, current);
	}

	/** 상세조회(select...)에는 저장된 회원을 돌려주고 나머지 호출은 그냥 통과시킨다. */
	private <T> T connect(T controller, String serviceField, Class<?> serviceType, Object current) {
		ReflectionTestUtils.setField(controller, serviceField, Proxy.newProxyInstance(getClass().getClassLoader(),
				new Class<?>[] { serviceType }, (proxy, method, args) -> method.getName().startsWith("select") ? current : null));
		ReflectionTestUtils.setField(controller, "egovMemberAccess", access);
		return controller;
	}

	private static EmplyrManageVO emplyrVO(String status) {
		EmplyrManageVO vo = new EmplyrManageVO();
		vo.setUniqId("TARGET");
		vo.setEmplyrSttusCode(status);
		return vo;
	}

	private static MberManageVO mberVO(String status) {
		MberManageVO vo = new MberManageVO();
		vo.setUniqId("TARGET");
		vo.setMberSttus(status);
		return vo;
	}

	private static EntrprsManageVO entrprsVO(String status) {
		EntrprsManageVO vo = new EntrprsManageVO();
		vo.setUniqId("TARGET");
		vo.setEntrprsMberSttus(status);
		return vo;
	}

	private void login(String sessionId, String loginId, String uniqId) {
		LoginVO login = new LoginVO();
		login.setUniqId(uniqId);
		registry.registerNewSession(sessionId, new EgovUserDetails(loginId, "password", true, login));
	}

	private void assertExpired(boolean expected, String... sessionIds) {
		for (String sessionId : List.of(sessionIds)) {
			assertEquals(expected, registry.getSessionInformation(sessionId).isExpired(), sessionId);
		}
	}

	private static MockHttpServletRequest loggedInRequest() {
		MockHttpServletRequest request = new MockHttpServletRequest();
		request.getSession().setAttribute("loginVO", new LoginVO());
		return request;
	}

}
