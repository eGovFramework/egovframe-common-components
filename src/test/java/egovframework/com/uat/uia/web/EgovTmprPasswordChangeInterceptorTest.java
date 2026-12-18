package egovframework.com.uat.uia.web;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Proxy;
import java.util.Collections;
import java.util.List;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.mock.web.MockHttpSession;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uat.uia.service.EgovLoginService;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) 회귀 테스트 - 임시 비밀번호 변경 강제.
 */
class EgovTmprPasswordChangeInterceptorTest {

	private boolean tmprInUse;
	private int checks;
	private EgovTmprPasswordChangeInterceptor interceptor;
	private MockHttpSession session;

	@BeforeEach
	void setUp() {
		EgovLoginService loginService = (EgovLoginService) Proxy.newProxyInstance(EgovLoginService.class.getClassLoader(),
				new Class<?>[] { EgovLoginService.class }, (proxy, method, args) -> {
					if ("isTemporaryPasswordInUse".equals(method.getName())) {
						checks++;
						return tmprInUse;
					}
					throw new UnsupportedOperationException(method.getName());
				});
		interceptor = new EgovTmprPasswordChangeInterceptor();
		interceptor.setLoginService(loginService);
		session = new MockHttpSession();
		tmprInUse = false;
		checks = 0;
	}

	private static void login(String id) {
		LoginVO login = null;
		if (id != null) {
			login = new LoginVO();
			login.setId(id);
			login.setUserSe("GNR");
		}
		final LoginVO user = login;
		new EgovUserDetailsHelper().setEgovUserDetailsService(new EgovUserDetailsService() {
			@Override
			public Object getAuthenticatedUser() {
				return user;
			}

			@Override
			public List<String> getAuthorities() {
				return Collections.<String>emptyList();
			}

			@Override
			public Boolean isAuthenticated() {
				return user != null;
			}
		});
	}

	/** 요청을 보내고, 통과하면 null 을, 막히면 리다이렉트 주소를 돌려준다. */
	private String request(String uri) throws Exception {
		MockHttpServletRequest request = new MockHttpServletRequest("GET", "/app" + uri);
		request.setContextPath("/app");
		request.setSession(session);
		MockHttpServletResponse response = new MockHttpServletResponse();
		boolean proceed = interceptor.preHandle(request, response, new Object());
		assertEquals(proceed, response.getRedirectedUrl() == null);
		return response.getRedirectedUrl();
	}

	@Test
	void userWithTmprPasswordIsSentToChangeView() throws Exception {
		login("victim01");
		tmprInUse = true;

		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/cop/ems/selectSndngMailList.do"));
		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/uat/uia/actionMain.do"));
		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/EgovContent.do"));
		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/uss/umt/EgovMberSelectUpdtView.do;jsessionid=1"));
		// 허용 경로처럼 보이게 꾸민 주소는 통과하지 못한다
		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/cop/bbs/tmprPasswordChange.do"));
		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/uat/uia/tmprPasswordChange.do/../actionMain.do"));
	}

	@Test
	void changeScreenAndLogoutStayOpen() throws Exception {
		login("victim01");
		tmprInUse = true;

		assertNull(request("/uat/uia/tmprPasswordChangeView.do"));
		assertNull(request("/uat/uia/tmprPasswordChange.do"));
		assertNull(request("/uat/uia/actionLogout.do"));
		assertNull(request("/css/egovframework/com/com.css"), "화면에 필요한 정적 자원은 막지 않는다.");
	}

	@Test
	void blockIsLiftedAsSoonAsPasswordIsChanged() throws Exception {
		login("victim01");
		tmprInUse = true;
		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/index.do"));

		tmprInUse = false; // 어느 화면에서든 비밀번호를 바꿈
		assertNull(request("/index.do"));
	}

	@Test
	void ordinaryUserIsCheckedOncePerSession() throws Exception {
		login("user01");

		assertNull(request("/index.do"));
		assertNull(request("/EgovContent.do"));
		assertNull(request("/cop/bbs/selectArticleList.do"));
		assertEquals(1, checks, "임시 비밀번호가 아닌 사용자는 세션에서 한 번만 조회한다.");

		// 같은 세션에서 다른 사용자로 로그인하면 다시 확인한다
		login("victim01");
		tmprInUse = true;
		assertEquals("/app/uat/uia/tmprPasswordChangeView.do", request("/index.do"));
	}

	@Test
	void anonymousRequestIsNotChecked() throws Exception {
		login(null);
		tmprInUse = true;

		assertNull(request("/uat/uia/egovLoginUsr.do"));
		assertNull(request("/cop/bbs/selectArticleList.do"));
		assertEquals(0, checks);
		assertFalse(session.getAttributeNames().hasMoreElements());
		assertTrue(true);
	}
}
