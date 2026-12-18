package egovframework.com.uat.uia.filter;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;

import java.util.Locale;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.mock.web.MockFilterChain;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.test.util.ReflectionTestUtils;

import egovframework.com.cmm.EgovMessageSource;

/**
 * KISA 보안취약점(KVE-2026-3789) - 인코딩한 로그인 주소로 로그인 필터를 건너뛸 수 없는지 확인한다.
 * (globals.properties 의 Globals.Auth = security 기준)
 */
class EgovSpringSecurityLoginFilterTest {

	private static final String LOGIN_PATH = "/uat/uia/egovLoginUsr.do";
	private static final String ACTION_LOGIN_PATH = "/uat/uia/actionLogin.do";

	private EgovSpringSecurityLoginFilter filter;
	private MockHttpServletResponse response;
	private MockFilterChain chain;

	@BeforeEach
	void setUp() {
		filter = new EgovSpringSecurityLoginFilter();
		ReflectionTestUtils.setField(filter, "egovMessageSource", new EgovMessageSource() {
			@Override
			public String getMessage(String code, Locale locale) {
				return code;
			}
		});
		response = new MockHttpServletResponse();
		chain = new MockFilterChain();
	}

	@ParameterizedTest
	@ValueSource(strings = { "/uat/uia/actionLogin.do", "/uat/uia/%61ctionLogin.do", "/%75at/uia/actionLogin%2Edo",
			"/uat/uia/actionLogin.do;jsessionid=1", "/uat/uia;a=b/%61ctionLogin.do" })
	void loginRequestCannotSkipFilter(String uri) throws Exception {
		for (String contextPath : new String[] { "", "/app" }) {
			setUp();
			// 공격 요청처럼 id 없이 Spring Security 파라미터(username)만 보낸다
			MockHttpServletRequest request = request("POST", contextPath, uri, ACTION_LOGIN_PATH);
			request.addParameter("username", "GNRwebmaster");
			request.addParameter("password", "password1!");

			filter.doFilter(request, response, chain);

			assertNull(chain.getRequest(), "필터를 건너뜀 : " + contextPath + uri);
			assertEquals(LOGIN_PATH, response.getForwardedUrl());
		}
	}

	@Test
	void otherRequestsPassThrough() throws Exception {
		filter.doFilter(request("POST", "", "/uss/umt/EgovMberSbscrb.do", "/uss/umt/EgovMberSbscrb.do"), response, chain);
		assertNotNull(chain.getRequest());

		chain = new MockFilterChain();
		filter.doFilter(request("GET", "", ACTION_LOGIN_PATH, ACTION_LOGIN_PATH), response, chain);
		assertNotNull(chain.getRequest());
	}

	private static MockHttpServletRequest request(String method, String contextPath, String uri, String servletPath) {
		MockHttpServletRequest request = new MockHttpServletRequest(method, contextPath + uri);
		request.setContextPath(contextPath);
		request.setServletPath(servletPath);
		return request;
	}
}
