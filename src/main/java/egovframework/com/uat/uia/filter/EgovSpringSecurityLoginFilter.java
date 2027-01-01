package egovframework.com.uat.uia.filter;

import java.io.IOException;
import java.util.Collections;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.Map;
import java.util.Vector;

import org.egovframe.rte.fdl.security.userdetails.EgovUserDetails;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.security.core.Authentication;
import org.springframework.security.web.context.HttpSessionSecurityContextRepository;
import org.springframework.security.web.servlet.util.matcher.PathPatternRequestMatcher;
import org.springframework.security.web.util.matcher.RequestMatcher;
import org.springframework.stereotype.Component;
import org.springframework.util.StringUtils;
import org.springframework.web.filter.OncePerRequestFilter;

import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.config.EgovLoginConfig;
import egovframework.com.cmm.service.EgovProperties;
import egovframework.com.uat.uia.service.EgovLoginService;
import egovframework.com.utl.sim.service.EgovClntInfo;
import jakarta.annotation.Resource;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletRequestWrapper;
import jakarta.servlet.http.HttpServletResponse;

@Component("egovSpringSecurityLoginFilter")
public class EgovSpringSecurityLoginFilter extends OncePerRequestFilter {

	private static final Logger LOGGER = LoggerFactory.getLogger(EgovSpringSecurityLoginFilter.class);

	private static final String LOGIN_PATH = "/uat/uia/egovLoginUsr.do";
	private static final String ACTION_LOGIN_PATH = "/uat/uia/actionLogin.do";
	private static final RequestMatcher ACTION_LOGIN_MATCHER = PathPatternRequestMatcher.withDefaults().matcher(ACTION_LOGIN_PATH);

	/**
	 * 실행환경(egovframe-rte-fdl-security)이 요청 주소를 지정하지 않은
	 * UsernamePasswordAuthenticationFilter 를 따로 등록하므로 Spring Security 기본 주소인 POST /login 도 인증을 처리한다.
	 * 그 경로는 이 필터의 로그인 잠금·가입 승인 검사를 거치지 않으므로 Spring Security 에 닿기 전에 막는다.
	 */
	private static final String DEFAULT_LOGIN_PATH = "/login";
	private static final RequestMatcher DEFAULT_LOGIN_MATCHER = PathPatternRequestMatcher.withDefaults().matcher(DEFAULT_LOGIN_PATH);

	@Resource(name = "loginService")
	private EgovLoginService loginService;

	@Resource(name = "egovLoginConfig")
	private EgovLoginConfig egovLoginConfig;

	@Resource(name = "egovMessageSource")
	private EgovMessageSource egovMessageSource;

	@Override
	protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain filterChain)
			throws ServletException, IOException {

		if (!"security".equals(EgovProperties.getProperty("Globals.Auth").trim())) {
			filterChain.doFilter(request, response);
			return;
		}

		if (isDefaultLoginUri(request)) {
			LOGGER.warn("Blocked POST {} from {}", DEFAULT_LOGIN_PATH, resolveClientIp(request));
			response.sendError(HttpServletResponse.SC_NOT_FOUND);
			return;
		}

		if (!isActionLoginUri(request)) {
			filterChain.doFilter(request, response);
			return;
		}

		String id = request.getParameter("id");
		String password = request.getParameter("password");
		String userSe = request.getParameter("userSe");

		if (!StringUtils.hasText(id) || !StringUtils.hasText(password)) {
			request.setAttribute("loginMessage", egovMessageSource.getMessage("fail.common.login", request.getLocale()));
			request.getRequestDispatcher(LOGIN_PATH).forward(request, response);
			return;
		}

		if (!StringUtils.hasText(userSe)) {
			userSe = "GNR";
		}

		LoginVO loginVO = new LoginVO();
		loginVO.setId(id.trim());
		loginVO.setPassword(password.trim());
		loginVO.setUserSe(userSe);

		if (egovLoginConfig.isLock()) {
			try {
				Map<?, ?> mapLockUserInfo = invokeSelectLoginIncorrect(loginVO);
				if (mapLockUserInfo != null) {
					// 로그인인증제한 처리
					String sLoginIncorrectCode = invokeProcessLoginIncorrect(loginVO, mapLockUserInfo);
					if (!sLoginIncorrectCode.equals("E")) {
						if (sLoginIncorrectCode.equals("L")) {
							request.setAttribute("loginMessage",
									egovMessageSource.getMessageArgs("fail.common.loginIncorrect", new Object[] { egovLoginConfig.getLockCount(), request.getLocale() }));
						} else if (sLoginIncorrectCode.equals("C")) {
							request.setAttribute("loginMessage", egovMessageSource.getMessage("fail.common.login", request.getLocale()));
						}
						request.getRequestDispatcher(LOGIN_PATH).forward(request, response);
						return;
					}
				} else {
					request.setAttribute("loginMessage", egovMessageSource.getMessage("fail.common.login", request.getLocale()));
					request.getRequestDispatcher(LOGIN_PATH).forward(request, response);
					return;
				}
			} catch (IllegalArgumentException e) {
				LOGGER.error("[{}] Login lock check failed : {}", e.getClass().getName(), e.getMessage());
				forwardToLoginFailure(request, response);
				return;
			} catch (LoginServiceInvocationException e) {
				logLoginBridgeFailure(e);
				forwardToLoginFailure(request, response);
				return;
			}
		}

		try {
			LoginVO resultVO = invokeActionLogin(loginVO);
			resultVO.setIp(resolveClientIp(request));

			if (resultVO != null && StringUtils.hasText(resultVO.getId())) {

				String securityUser = resultVO.getUserSe().concat(resultVO.getId());
				String securityPass = password.trim();
				if (!StringUtils.hasText(securityPass)) {
					LOGGER.warn("Login succeeded but uniqId is empty for user {}", securityUser);
					forwardToLoginFailure(request, response);
					return;
				}

				HttpServletRequest wrapped = new LoginFormSpringSecurityParameterWrapper(request, securityUser, securityPass);
				filterChain.doFilter(wrapped, response);

				// CSRF 오류나 동시 접속 제한으로 거부된 로그인이 기존 사용자의 로그인 정보를 덮어쓰지 않도록 인증된 뒤에 저장한다.
				// 세션 고정 방지는 Spring Security(session fixation protection)에 위임한다.
				// invalidate()는 CSRF 토큰·SecurityContext·frameset(_left) 세션을 깨뜨린다.
				if (isAuthenticated(request, resultVO)) {
					jakarta.servlet.http.HttpSession session = request.getSession();
					session.setAttribute("loginVO", resultVO);
					session.setAttribute("accessUser", securityUser);
				}
			} else {
				forwardToLoginFailure(request, response);
			}
		} catch (IllegalArgumentException e) {
			LOGGER.error("[{}] Login bridge processing failed : {}", e.getClass().getName(), e.getMessage());
			forwardToLoginFailure(request, response);
		} catch (LoginServiceInvocationException e) {
			logLoginBridgeFailure(e);
			forwardToLoginFailure(request, response);
		}
	}

	/** Spring Security 가 세션에 저장한 인증 정보가 지금 로그인한 회원의 것인지 확인한다. */
	private static boolean isAuthenticated(HttpServletRequest request, LoginVO loginVO) {
		Authentication authentication = new HttpSessionSecurityContextRepository().loadDeferredContext(request).get().getAuthentication();
		return authentication != null && authentication.getPrincipal() instanceof EgovUserDetails user
				&& user.getEgovUserVO() instanceof LoginVO authenticated
				&& loginVO.getUniqId().equals(authenticated.getUniqId());
	}

	private LoginVO invokeActionLogin(LoginVO loginVO) {
		try {
			return loginService.actionLogin(loginVO);
		} catch (IllegalArgumentException e) {
			throw e;
		} catch (Exception e) {
			throw new LoginServiceInvocationException(e);
		}
	}

	private Map<?, ?> invokeSelectLoginIncorrect(LoginVO loginVO) {
		try {
			return loginService.selectLoginIncorrect(loginVO);
		} catch (IllegalArgumentException e) {
			throw e;
		} catch (Exception e) {
			throw new LoginServiceInvocationException(e);
		}
	}

	private String invokeProcessLoginIncorrect(LoginVO loginVO, Map<?, ?> mapLockUserInfo) {
		try {
			return loginService.processLoginIncorrect(loginVO, mapLockUserInfo);
		} catch (IllegalArgumentException e) {
			throw e;
		} catch (Exception e) {
			throw new LoginServiceInvocationException(e);
		}
	}

	private String resolveClientIp(HttpServletRequest request) {
		try {
			return EgovClntInfo.getClntIP(request);
		} catch (IllegalArgumentException e) {
			LOGGER.warn("[{}] Failed to resolve client IP : {}", e.getClass().getName(), e.getMessage());
			return "";
		} catch (Exception e) {
			LOGGER.warn("[{}] Failed to resolve client IP : {}", e.getClass().getName(), e.getMessage());
			return "";
		}
	}

	private void forwardToLoginFailure(HttpServletRequest request, HttpServletResponse response)
			throws ServletException, IOException {
		request.setAttribute("loginMessage",
				egovMessageSource.getMessage("fail.common.login", request.getLocale()));
		request.getRequestDispatcher(LOGIN_PATH).forward(request, response);
	}

	private static void logLoginBridgeFailure(Exception e) {
		Throwable cause = e.getCause() != null ? e.getCause() : e;
		LOGGER.error("[{}] Login bridge processing failed : {}", cause.getClass().getName(), cause.getMessage());
	}

	private static final class LoginServiceInvocationException extends RuntimeException {

		private static final long serialVersionUID = 1L;

		LoginServiceInvocationException(Throwable cause) {
			super(cause);
		}
	}

	/**
	 * 로그인 처리 요청인지 확인한다.
	 * KISA 보안취약점 조치(KVE-2026-3789) - 원본 주소 문자열(getRequestURI)로 비교하면 /uat/uia/%61ctionLogin.do 처럼
	 * 인코딩한 주소가 이 필터(로그인 잠금·가입 승인 검사)를 건너뛰고 Spring Security 로그인 처리에 도달한다.
	 * Spring Security 와 같은 방식(디코딩된 경로)으로 비교하고, 컨테이너가 디코딩한 경로도 함께 확인한다.
	 */
	private static boolean isActionLoginUri(HttpServletRequest request) {
		return "POST".equalsIgnoreCase(request.getMethod())
				&& (ACTION_LOGIN_MATCHER.matches(request) || ACTION_LOGIN_PATH.equals(getDecodedPath(request)));
	}

	/**
	 * Spring Security 기본 로그인 처리 주소(POST /login) 요청인지 확인한다.
	 * 기본 UsernamePasswordAuthenticationFilter 와 같은 방식으로 비교하고, 컨테이너가 디코딩한 경로도 함께 확인한다.
	 */
	private static boolean isDefaultLoginUri(HttpServletRequest request) {
		return "POST".equalsIgnoreCase(request.getMethod())
				&& (DEFAULT_LOGIN_MATCHER.matches(request) || DEFAULT_LOGIN_PATH.equals(getDecodedPath(request)));
	}

	private static String getDecodedPath(HttpServletRequest request) {
		String servletPath = request.getServletPath() == null ? "" : request.getServletPath();
		return request.getPathInfo() == null ? servletPath : servletPath + request.getPathInfo();
	}

	private static final class LoginFormSpringSecurityParameterWrapper extends HttpServletRequestWrapper {

		private final String securityUsername;
		private final String securityPassword;
		private Map<String, String[]> cachedParameterMap;

		LoginFormSpringSecurityParameterWrapper(HttpServletRequest request, String securityUsername,
				String securityPassword) {
			super(request);
			this.securityUsername = securityUsername;
			this.securityPassword = securityPassword;
		}

		@Override
		public String getParameter(String name) {
			if ("username".equals(name)) {
				return securityUsername;
			}
			if ("password".equals(name)) {
				return securityPassword;
			}
			return super.getParameter(name);
		}

		@Override
		public String[] getParameterValues(String name) {
			if ("username".equals(name)) {
				return new String[] { securityUsername };
			}
			if ("password".equals(name)) {
				return new String[] { securityPassword };
			}
			return super.getParameterValues(name);
		}

		@Override
		public Map<String, String[]> getParameterMap() {
			if (cachedParameterMap == null) {
				Map<String, String[]> map = new HashMap<>(super.getParameterMap());
				map.put("username", new String[] { securityUsername });
				map.put("password", new String[] { securityPassword });
				cachedParameterMap = Collections.unmodifiableMap(map);
			}
			return cachedParameterMap;
		}

		@Override
		public Enumeration<String> getParameterNames() {
			Vector<String> names = new Vector<>(Collections.list(super.getParameterNames()));
			if (!names.contains("username")) {
				names.add("username");
			}
			if (!names.contains("password")) {
				names.add("password");
			}
			return names.elements();
		}
	}
}
