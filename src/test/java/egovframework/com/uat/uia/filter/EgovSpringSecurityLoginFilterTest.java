package egovframework.com.uat.uia.filter;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;

import java.lang.reflect.Proxy;
import java.util.Locale;

import org.egovframe.rte.fdl.security.userdetails.EgovUserDetails;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.mock.web.MockFilterChain;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.context.SecurityContextImpl;
import org.springframework.security.web.context.HttpSessionSecurityContextRepository;
import org.springframework.test.util.ReflectionTestUtils;

import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.config.EgovLoginConfig;
import egovframework.com.uat.uia.service.EgovLoginService;
import jakarta.servlet.FilterChain;
import jakarta.servlet.http.HttpServletRequest;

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

	/**
	 * Spring Security 기본 로그인 주소(POST /login)는 로그인 잠금·가입 승인 검사를 거치지 않으므로 차단한다.
	 * servletPath 를 비워 주소 비교(PathPatternRequestMatcher)만으로도 막히는지, 넣어서 컨테이너 경로로도 막히는지 함께 본다.
	 */
	@ParameterizedTest
	@ValueSource(strings = { "/login", "/%6Cogin", "/login;jsessionid=1", "/logi%6E" })
	void defaultLoginUrlIsBlocked(String uri) throws Exception {
		for (String contextPath : new String[] { "", "/app" }) {
			for (String servletPath : new String[] { "", "/login" }) {
				setUp();
				MockHttpServletRequest request = request("POST", contextPath, uri, servletPath);
				request.addParameter("username", "GNRwebmaster");
				request.addParameter("password", "password1!");

				filter.doFilter(request, response, chain);

				assertNull(chain.getRequest(), "차단되지 않음 : " + contextPath + uri + " (servletPath=" + servletPath + ")");
				assertEquals(404, response.getStatus());
			}
		}
	}

	@Test
	void requestsOtherThanDefaultLoginPostPassThrough() throws Exception {
		filter.doFilter(request("GET", "", "/login", "/login"), response, chain);
		assertNotNull(chain.getRequest());

		for (String uri : new String[] { "/login.do", "/uss/ion/tir/login.do", "/loginX", "/x/login" }) {
			chain = new MockFilterChain();
			filter.doFilter(request("POST", "", uri, uri), response, chain);
			assertNotNull(chain.getRequest(), "잘못 차단됨 : " + uri);
		}
	}

	@Test
	void acceptedLoginIsStoredInSession() throws Exception {
		MockHttpServletRequest request = loginRequest();
		LoginVO bob = member("BOB");

		login(request, bob, (req, res) -> authenticate((HttpServletRequest) req, "BOB"));

		assertSame(bob, request.getSession().getAttribute("loginVO"));
		assertEquals("GNRBOB", request.getSession().getAttribute("accessUser"));
	}

	/** 아이디와 비밀번호가 맞아도 CSRF 오류나 동시 접속 제한으로 Spring Security 가 로그인을 거부할 수 있다. */
	@Test
	void refusedLoginIsNotStoredInSession() throws Exception {
		MockHttpServletRequest request = loginRequest();

		login(request, member("BOB"), (req, res) -> { });

		assertNull(request.getSession().getAttribute("loginVO"));
		assertNull(request.getSession().getAttribute("accessUser"));
	}

	@Test
	void refusedLoginKeepsCurrentMember() throws Exception {
		MockHttpServletRequest request = loginRequest();
		LoginVO alice = member("ALICE");
		login(request, alice, (req, res) -> authenticate((HttpServletRequest) req, "ALICE"));

		login(request, member("BOB"), (req, res) -> { });

		assertSame(alice, request.getSession().getAttribute("loginVO"));
		assertEquals("GNRALICE", request.getSession().getAttribute("accessUser"));
	}

	private void login(MockHttpServletRequest request, LoginVO member, FilterChain springSecurity) throws Exception {
		ReflectionTestUtils.setField(filter, "egovLoginConfig", new EgovLoginConfig());
		ReflectionTestUtils.setField(filter, "loginService", Proxy.newProxyInstance(getClass().getClassLoader(),
				new Class<?>[] { EgovLoginService.class }, (proxy, method, args) -> "actionLogin".equals(method.getName()) ? member : null));
		filter.doFilter(request, response, springSecurity);
	}

	private static void authenticate(HttpServletRequest request, String id) {
		EgovUserDetails principal = new EgovUserDetails(id, "password", true, member(id));
		request.getSession().setAttribute(HttpSessionSecurityContextRepository.SPRING_SECURITY_CONTEXT_KEY,
				new SecurityContextImpl(new UsernamePasswordAuthenticationToken(principal, null, principal.getAuthorities())));
	}

	private static LoginVO member(String id) {
		LoginVO member = new LoginVO();
		member.setId(id);
		member.setUserSe("GNR");
		member.setUniqId(id);
		return member;
	}

	private static MockHttpServletRequest loginRequest() {
		MockHttpServletRequest request = request("POST", "", ACTION_LOGIN_PATH, ACTION_LOGIN_PATH);
		request.addParameter("id", "BOB");
		request.addParameter("password", "password1!");
		return request;
	}

	private static MockHttpServletRequest request(String method, String contextPath, String uri, String servletPath) {
		MockHttpServletRequest request = new MockHttpServletRequest(method, contextPath + uri);
		request.setContextPath(contextPath);
		request.setServletPath(servletPath);
		return request;
	}
}
