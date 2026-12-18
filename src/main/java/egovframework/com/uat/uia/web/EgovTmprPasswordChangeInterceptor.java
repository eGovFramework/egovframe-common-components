package egovframework.com.uat.uia.web;

import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

import org.springframework.web.servlet.HandlerInterceptor;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uat.uia.service.EgovLoginService;
import jakarta.annotation.Resource;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import jakarta.servlet.http.HttpSession;

/**
 * 임시 비밀번호 변경 강제
 *
 * <p>2026.12.10 KISA 보안취약점 조치(KVE-2026-3639). 비밀번호 찾기로 발급한 임시 비밀번호를 아직 쓰고 있는
 * 사용자는 비밀번호 변경 화면과 로그아웃 외의 요청을 할 수 없다. 로그인 경로(컨트롤러, 시큐리티 로그인 필터)와
 * 관계없이 적용되도록 로그인 시점이 아니라 요청마다 확인한다.</p>
 *
 * <p>임시 비밀번호를 쓰지 않는 것으로 확인된 사용자는 그 결과를 세션에 적어 두고 다시 조회하지 않는다.
 * 쓰고 있는 동안에는 요청마다 다시 확인하므로, 비밀번호를 바꾸면(어느 화면에서 바꾸든) 곧바로 풀린다.</p>
 *
 * @since 2026.12.10
 */
public class EgovTmprPasswordChangeInterceptor implements HandlerInterceptor {

	/** 임시 비밀번호를 쓰지 않는 것으로 확인된 사용자(사용자구분:ID)를 적어 두는 세션 속성 */
	public static final String CHECKED_USER_ATTRIBUTE = "egovTmprPasswordCheckedUser";

	/** 임시 비밀번호 변경 화면 */
	public static final String CHANGE_VIEW_PATH = "/uat/uia/tmprPasswordChangeView.do";

	/** 임시 비밀번호 변경 처리 */
	public static final String CHANGE_PATH = "/uat/uia/tmprPasswordChange.do";

	/** 임시 비밀번호를 쓰는 동안에도 허용하는 요청 */
	private static final Set<String> ALLOWED_PATHS = Collections.unmodifiableSet(new HashSet<>(Arrays.asList(
			CHANGE_VIEW_PATH, CHANGE_PATH, "/uat/uia/actionLogout.do", "/uat/uia/actionSecurityLogout.do",
			"/uat/uia/egovLoginUsr.do")));

	@Resource(name = "loginService")
	private EgovLoginService loginService;

	public void setLoginService(EgovLoginService loginService) {
		this.loginService = loginService;
	}

	@Override
	public boolean preHandle(HttpServletRequest request, HttpServletResponse response, Object handler) throws Exception {
		String path = requestPath(request);
		if (!path.endsWith(".do")) {
			return true;
		}

		Object principal = EgovUserDetailsHelper.getAuthenticatedUser();
		if (!(principal instanceof LoginVO)) {
			return true;
		}
		LoginVO user = (LoginVO) principal;
		if (isBlank(user.getId()) || isBlank(user.getUserSe())) {
			return true;
		}

		String userKey = user.getUserSe() + ":" + user.getId();
		HttpSession session = request.getSession(false);
		if (session != null && userKey.equals(session.getAttribute(CHECKED_USER_ATTRIBUTE))) {
			return true;
		}

		if (!loginService.isTemporaryPasswordInUse(user)) {
			if (session != null) {
				session.setAttribute(CHECKED_USER_ATTRIBUTE, userKey);
			}
			return true;
		}

		if (ALLOWED_PATHS.contains(path)) {
			return true;
		}
		response.sendRedirect(request.getContextPath() + CHANGE_VIEW_PATH);
		return false;
	}

	/** 컨텍스트 경로와 경로 매개변수(;jsessionid 등)를 뺀 요청 경로 */
	private static String requestPath(HttpServletRequest request) {
		String uri = request.getRequestURI() == null ? "" : request.getRequestURI();
		String contextPath = request.getContextPath();
		if (contextPath != null && !contextPath.isEmpty() && uri.startsWith(contextPath)) {
			uri = uri.substring(contextPath.length());
		}
		int semicolon = uri.indexOf(';');
		return semicolon > -1 ? uri.substring(0, semicolon) : uri;
	}

	private static boolean isBlank(String value) {
		return value == null || value.trim().isEmpty();
	}
}
