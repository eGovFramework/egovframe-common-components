package egovframework.com.uat.uia.filter;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;

import org.egovframe.rte.fdl.security.config.EgovSecurityConfig;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.security.web.csrf.HttpSessionCsrfTokenRepository;
import org.springframework.security.web.csrf.XorCsrfTokenRequestAttributeHandler;
import org.springframework.stereotype.Component;
import org.springframework.util.StringUtils;
import org.springframework.web.filter.OncePerRequestFilter;

import egovframework.com.cmm.service.EgovProperties;
import jakarta.annotation.Resource;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.servlet.http.HttpSession;

@Component("egovSpringSecurityLogoutFilter")
public class EgovSpringSecurityLogoutFilter extends OncePerRequestFilter {

	private static final String ACTION_LOGOUT_PATH = "/uat/uia/actionLogout.do";
	private static final String DEFAULT_LOGOUT_SUCCESS_URL = "/uat/uia/egovLoginUsr.do";

	@Resource(name = "egovSecurityConfig")
	private EgovSecurityConfig egovSecurityConfig;

	@Override
	protected boolean shouldNotFilter(HttpServletRequest request) {
		if (!"security".equals(EgovProperties.getProperty("Globals.Auth").trim())) {
			return true;
		}
		return !ACTION_LOGOUT_PATH.equals(normalizeRequestUri(request));
	}

	@Override
	protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain filterChain)
			throws ServletException, IOException {

		// 로그아웃은 POST 요청만 처리한다(GET 위조 요청 차단).
		if (!"POST".equalsIgnoreCase(request.getMethod())) {
			response.setHeader("Allow", "POST");
			response.sendError(HttpServletResponse.SC_METHOD_NOT_ALLOWED);
			return;
		}

		HttpSession session = request.getSession(false);

		// 이 필터는 springSecurityFilterChain 보다 먼저 실행되어 CSRF 필터를 거치지 않으므로, 세션의 CSRF 토큰을 여기서 직접 검사한다.
		if (session != null && egovSecurityConfig != null && egovSecurityConfig.isCsrf() && !hasValidCsrfToken(request)) {
			response.sendError(HttpServletResponse.SC_FORBIDDEN);
			return;
		}

		if (session != null) {
			session.removeAttribute("loginVO");
			session.removeAttribute("accessUser");
			session.invalidate();
		}

		response.sendRedirect(request.getContextPath() + resolveLogoutSuccessUrl());
	}

	private static boolean hasValidCsrfToken(HttpServletRequest request) {
		CsrfToken sessionToken = new HttpSessionCsrfTokenRepository().loadToken(request);
		if (sessionToken == null) {
			return false;
		}
		String actual = new XorCsrfTokenRequestAttributeHandler().resolveCsrfTokenValue(request, sessionToken);
		return actual != null && MessageDigest.isEqual(actual.getBytes(StandardCharsets.UTF_8),
				sessionToken.getToken().getBytes(StandardCharsets.UTF_8));
	}

	private String resolveLogoutSuccessUrl() {
		String logoutSuccessUrl = egovSecurityConfig != null ? egovSecurityConfig.getLogoutSuccessUrl() : null;
		if (!StringUtils.hasText(logoutSuccessUrl)) {
			logoutSuccessUrl = DEFAULT_LOGOUT_SUCCESS_URL;
		}
		return logoutSuccessUrl.startsWith("/") ? logoutSuccessUrl : "/" + logoutSuccessUrl;
	}

	private static String normalizeRequestUri(HttpServletRequest request) {
		String uri = stripContextPath(request);
		int semicolonIndex = uri.indexOf(';');
		if (semicolonIndex > -1) {
			uri = uri.substring(0, semicolonIndex);
		}
		return uri;
	}

	private static String stripContextPath(HttpServletRequest request) {
		String contextPath = request.getContextPath();
		String uri = request.getRequestURI();
		if (StringUtils.hasText(contextPath) && uri.startsWith(contextPath)) {
			return uri.substring(contextPath.length());
		}
		return uri;
	}

}
