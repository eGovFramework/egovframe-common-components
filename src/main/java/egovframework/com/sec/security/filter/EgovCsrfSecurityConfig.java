package egovframework.com.sec.security.filter;

import java.io.IOException;
import java.util.List;

import org.egovframe.rte.fdl.security.config.EgovSecurityConfig;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.config.BeanIds;
import org.springframework.security.web.FilterChainProxy;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.security.web.csrf.CsrfToken;
import org.springframework.security.web.csrf.HttpSessionCsrfTokenRepository;
import org.springframework.web.filter.OncePerRequestFilter;

import jakarta.servlet.Filter;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

/**
 * Servlet ApplicationContext용 Spring Security 필터 체인 및 CSRF 토큰 노출 필터 구성.
 * <p>
 * Root Context의 {@link org.egovframe.rte.fdl.security.config.EgovSecurityConfiguration}에서
 * 생성한 {@link SecurityFilterChain}(CSRF 포함)을 {@link FilterChainProxy}로 노출하고,
 * {@code csrf=true}일 때 CSRF 토큰을 JSP/AJAX에서 사용할 수 있도록 {@code _csrf} 요청 속성으로 노출한다.
 * </p>
 */
@Configuration
public class EgovCsrfSecurityConfig {

	@Bean(name = { BeanIds.SPRING_SECURITY_FILTER_CHAIN, BeanIds.FILTER_CHAIN_PROXY })
	public FilterChainProxy springSecurityFilterChain(SecurityFilterChain securityFilterChain) {
		return new FilterChainProxy(List.of(securityFilterChain));
	}

	@Bean(name = "egovCsrfTokenAttributeFilter")
	public Filter egovCsrfTokenAttributeFilter(EgovSecurityConfig egovSecurityConfig) {
		return new CsrfTokenAttributeFilter(egovSecurityConfig);
	}

	/**
	 * 시큐리티 필터 체인을 거치지 않은 요청(예: 로그인 실패 때 로그인 필터가 로그인 화면으로 forward)에서 쓸 CSRF 토큰을 만든다.
	 * 세션에 저장된 원본 토큰을 화면에 그대로 내보내면 검증(XorCsrfTokenRequestAttributeHandler)에서 거부되므로,
	 * 필터 체인이 하는 것과 같은 방식으로 가린 토큰을 돌려준다. 세션에 토큰이 없으면 null.
	 */
	public static CsrfToken maskedSessionToken(HttpServletRequest request, HttpServletResponse response,
			HttpSessionCsrfTokenRepository repository) {
		CsrfToken sessionToken = repository.loadToken(request);
		if (sessionToken == null) {
			return null;
		}
		new org.springframework.security.web.csrf.XorCsrfTokenRequestAttributeHandler().handle(request, response, () -> sessionToken);
		Object masked = request.getAttribute(CsrfToken.class.getName());
		return masked instanceof CsrfToken token ? token : null;
	}

	private static final class CsrfTokenAttributeFilter extends OncePerRequestFilter {

		private final EgovSecurityConfig egovSecurityConfig;
		private final HttpSessionCsrfTokenRepository csrfTokenRepository = new HttpSessionCsrfTokenRepository();

		private CsrfTokenAttributeFilter(EgovSecurityConfig egovSecurityConfig) {
			this.egovSecurityConfig = egovSecurityConfig;
		}

		@Override
		protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain filterChain)
				throws ServletException, IOException {

			if (egovSecurityConfig.isCsrf()) {
				exposeCsrfToken(request, response, csrfTokenRepository);
			}

			filterChain.doFilter(request, response);
		}

		private static void exposeCsrfToken(HttpServletRequest request, HttpServletResponse response, HttpSessionCsrfTokenRepository repository) {
			CsrfToken csrfToken = resolveCsrfToken(request, response, repository);
			if (csrfToken != null) {
				request.setAttribute("_csrf", csrfToken);
				request.setAttribute(csrfToken.getParameterName(), csrfToken);
				request.setAttribute(CsrfToken.class.getName(), csrfToken);
			}
		}

		private static CsrfToken resolveCsrfToken(HttpServletRequest request, HttpServletResponse response, HttpSessionCsrfTokenRepository repository) {
			Object csrfAttribute = request.getAttribute("_csrf");
			if (csrfAttribute instanceof CsrfToken token) {
				return token;
			}

			Object tokenAttribute = request.getAttribute(CsrfToken.class.getName());
			if (tokenAttribute instanceof CsrfToken token) {
				return token;
			}

			return maskedSessionToken(request, response, repository);
		}
	}

}
