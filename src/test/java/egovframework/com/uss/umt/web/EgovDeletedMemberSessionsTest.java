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

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovAuthorityReloader;
import egovframework.com.cmm.util.EgovDeletedMemberSessions;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uss.umt.service.EgovEmplyrManageService;
import egovframework.com.uss.umt.service.EgovEntrprsManageService;
import egovframework.com.uss.umt.service.EgovMberManageService;

/** 회원 관리 화면에서 삭제한 회원의 로그인 세션만 만료되는지 확인한다. */
class EgovDeletedMemberSessionsTest {

	@FunctionalInterface
	private interface Deletion {
		void run(EgovDeletedMemberSessionsTest test) throws Exception;
	}

	private final SessionRegistryImpl registry = new SessionRegistryImpl();
	private final EgovDeletedMemberSessions sessions = new EgovDeletedMemberSessions();
	private EgovUserDetailsService originalUserDetailsService;

	@BeforeEach
	void setUp() {
		ReflectionTestUtils.setField(sessions, "sessionRegistry", registry);
		originalUserDetailsService = new EgovUserDetailsHelper().getEgovUserDetailsService();
		new EgovUserDetailsHelper().setEgovUserDetailsService(stub(EgovUserDetailsService.class, Boolean.TRUE));
	}

	@AfterEach
	void restoreUserDetailsService() {
		new EgovUserDetailsHelper().setEgovUserDetailsService(originalUserDetailsService);
	}

	static Stream<Arguments> deletions() {
		return Stream.of(
				Arguments.of("업무사용자", (Deletion) t -> {
					EgovEmplyrManageController controller = new EgovEmplyrManageController();
					t.connect(controller, "emplyrManageService", stub(EgovEmplyrManageService.class, null));
					controller.deleteUser("USR03:DELETED", null, new ExtendedModelMap());
				}),
				Arguments.of("일반회원", (Deletion) t -> {
					EgovMberManageController controller = new EgovMberManageController();
					t.connect(controller, "mberManageService", stub(EgovMberManageService.class, null));
					controller.deleteMber("USR01:DELETED", null, loggedInRequest(), new ExtendedModelMap());
				}),
				Arguments.of("기업회원", (Deletion) t -> {
					EgovEntrprsManageController controller = new EgovEntrprsManageController();
					t.connect(controller, "entrprsManageService", stub(EgovEntrprsManageService.class, null));
					controller.deleteEntrprsMber("USR02:DELETED", null, loggedInRequest(), new ExtendedModelMap());
				}));
	}

	@ParameterizedTest(name = "{0}")
	@MethodSource("deletions")
	void deletingMemberExpiresOnlyThatMembersSessions(String name, Deletion deletion) throws Exception {
		login("pc", "GNRmember", "DELETED");
		login("mobile", "GNRmember", "DELETED");
		login("other", "GNRother", "OTHER");

		deletion.run(this);

		assertExpired(true, "pc", "mobile");
		assertExpired(false, "other");
	}

	@Test
	void expiresEveryMemberInDeletedList() {
		login("first", "GNRfirst", "FIRST");
		login("second", "USRsecond", "SECOND");
		login("other", "GNRother", "OTHER");

		sessions.expire("USR01:FIRST,USR03:SECOND");

		assertExpired(true, "first", "second");
		assertExpired(false, "other");
	}

	/** 세션 목록은 로그인 ID 로 묶이므로, 삭제한 회원의 만료된 세션이 남아 있어도 같은 ID 의 새 회원을 구분해야 한다. */
	@Test
	void distinguishesMemberWhoReusesDeletedId() {
		login("old", "GNRmember", "OLD");
		sessions.expire("USR01:OLD");
		login("new", "GNRmember", "NEW");

		sessions.expire("USR01:OLD");
		assertExpired(false, "new");

		sessions.expire("USR01:NEW");
		assertExpired(true, "old", "new");
	}

	private void connect(Object controller, String serviceField, Object service) {
		ReflectionTestUtils.setField(controller, serviceField, service);
		ReflectionTestUtils.setField(controller, "egovAuthorityReloader", new EgovAuthorityReloader());
		ReflectionTestUtils.setField(controller, "egovDeletedMemberSessions", sessions);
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

	private static <T> T stub(Class<T> type, Boolean authenticated) {
		return type.cast(Proxy.newProxyInstance(EgovDeletedMemberSessionsTest.class.getClassLoader(), new Class<?>[] { type },
				(proxy, method, args) -> "isAuthenticated".equals(method.getName()) ? authenticated : null));
	}

}
