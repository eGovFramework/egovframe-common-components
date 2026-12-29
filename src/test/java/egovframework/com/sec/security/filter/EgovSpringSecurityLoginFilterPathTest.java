package egovframework.com.sec.security.filter;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.springframework.mock.web.MockHttpServletRequest;

/**
 * KISA 보안취약점(KVE-2026-3789) 보완 - 로그인 처리 URL 판별(EgovSpringSecurityLoginFilter.isLoginProcessRequest) 단위 검증
 *
 * <p>DB 없이 실행된다. 인코딩·경로 파라미터·컨텍스트 경로가 붙은 로그인 주소는 모두 로그인 요청으로 판별해야 하고
 * (필터를 건너뛰지 못함), 로그인 주소를 포함하기만 하는 다른 주소는 로그인 요청이 아니어야 한다.</p>
 *
 * <pre>
 *  수정일        수정자        수정내용
 *  ----------   --------   ---------------------------
 *  2026.12.21   유지보수        최초 생성
 * </pre>
 */
class EgovSpringSecurityLoginFilterPathTest {

	private static final String LOGIN_PROCESS_URL = "/uat/uia/actionLogin.do";

	/**
	 * @param rawUri      브라우저가 보낸 원본 주소(컨텍스트 경로 제외, 인코딩 그대로)
	 * @param servletPath 컨테이너가 디코딩·';' 제거한 servletPath (DispatcherServlet 매핑 "/")
	 */
	@ParameterizedTest
	@CsvSource({
		"/uat/uia/actionLogin.do,                 /uat/uia/actionLogin.do",
		"/uat/uia/%61ctionLogin.do,               /uat/uia/actionLogin.do",
		"/%75at/uia/actionLogin%2Edo,             /uat/uia/actionLogin.do",
		"/uat/uia/actionLogin.do;jsessionid=1,    /uat/uia/actionLogin.do",
		"/uat/uia;a=b/%61ctionLogin.do,           /uat/uia/actionLogin.do",
		"/uat/uia/actionLogin.do/,                /uat/uia/actionLogin.do/"
	})
	void loginProcessUrlVariantsAreRecognized(String rawUri, String servletPath) {
		for (String contextPath : new String[] { "", "/app" }) {
			assertTrue(EgovSpringSecurityLoginFilter.isLoginProcessRequest(request(contextPath, rawUri, servletPath), LOGIN_PROCESS_URL),
					"로그인 요청으로 판별되지 않음(필터 우회 가능) : " + contextPath + rawUri);
			// servletPath 보조 비교 없이, 원본 주소를 디코딩·정규화한 경로만으로도 판별되어야 한다
			assertTrue(EgovSpringSecurityLoginFilter.isLoginProcessRequest(request(contextPath, rawUri, ""), LOGIN_PROCESS_URL),
					"디코딩 경로 비교만으로 판별되지 않음 : " + contextPath + rawUri);
		}
	}

	@ParameterizedTest
	@CsvSource({
		"/uat/uia/egovLoginUsr.do,                /uat/uia/egovLoginUsr.do",
		"/x/uat/uia/actionLogin.do,               /x/uat/uia/actionLogin.do",
		"/uat/uia/actionLogin.do.bak,             /uat/uia/actionLogin.do.bak",
		"/uat/uia/actionLoginX.do,                /uat/uia/actionLoginX.do",
		"/uat/uia/ActionLogin.do,                 /uat/uia/ActionLogin.do",
		"/uss/umt/EgovMberSbscrb.do,              /uss/umt/EgovMberSbscrb.do"
	})
	void otherUrlsAreNotLoginRequests(String rawUri, String servletPath) {
		for (String contextPath : new String[] { "", "/app" }) {
			assertFalse(EgovSpringSecurityLoginFilter.isLoginProcessRequest(request(contextPath, rawUri, servletPath), LOGIN_PROCESS_URL),
					"로그인 요청이 아닌데 로그인 요청으로 판별됨 : " + contextPath + rawUri);
		}
	}

	private static MockHttpServletRequest request(String contextPath, String rawUri, String servletPath) {
		MockHttpServletRequest request = new MockHttpServletRequest("POST", contextPath + rawUri);
		request.setContextPath(contextPath);
		request.setServletPath(servletPath);
		return request;
	}
}
