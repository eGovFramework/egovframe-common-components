package egovframework.com.sec.security.authz;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.http.HttpMethod;
import org.springframework.stereotype.Controller;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;
import org.springframework.test.web.servlet.request.MockMvcRequestBuilders;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.bind.annotation.RequestMethod;
import org.springframework.web.context.WebApplicationContext;
import org.springframework.web.method.HandlerMethod;
import org.springframework.web.servlet.HandlerExceptionResolver;
import org.springframework.web.servlet.mvc.method.RequestMappingInfo;
import org.springframework.web.servlet.mvc.method.annotation.RequestMappingHandlerMapping;
import org.springframework.web.servlet.view.InternalResourceViewResolver;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.RequireAdmin;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.test.EgovAbstractTestJUnit;

/**
 * 관리자 전용 URL 인가 회귀 테스트(KVE-2026-3393)
 *
 * <p>@RequireAdmin 어노테이션이 붙어 있는지만 보는 것이 아니라, 실제 요청을 DispatcherServlet 으로 보내
 * 일반 사용자(ROLE_USER)는 403 으로 거부되고 관리자(ROLE_ADMIN)는 거부되지 않는지 확인한다.</p>
 *
 * <p>컨트롤러(AOP 프록시)와 예외 처리기는 애플리케이션 컨텍스트의 것을 그대로 쓴다. 테스트 컨텍스트에 함께
 * 올라오는 세션 방식 인터셉터(EgovAccessInterceptor, AuthenticInterceptor)는 세션·DB 권한 데이터에 따라
 * 먼저 로그인 화면으로 돌려보내므로 제외하고, 메서드 단위 관리자 검사만 확인한다.</p>
 *
 * <p>대상은 등록된 핸들러 매핑에서 직접 읽는다. /sym, /sec, /utl/sys 아래에 새 URL 을 추가하면서 관리자
 * 검사를 빠뜨리면 이 테스트가 실패한다. 일반 사용자에게 열어야 하는 URL 은 {@link #OPEN_TO_USERS} 에
 * 사유와 함께 추가한다.</p>
 */
class EgovAdminEndpointAuthorizationTest extends EgovAbstractTestJUnit {

	/** 관리자 전용 영역 */
	private static final List<String> ADMIN_PREFIXES = Arrays.asList("/sym/", "/sec/", "/utl/sys/");

	/** 관리자 전용 영역 안에 있지만 일반 사용자에게 열려 있어야 하는 URL */
	private static final Set<String> OPEN_TO_USERS = new HashSet<>(Arrays.asList(
			// 접근 거부 안내 화면(accessDeniedUrl)
			"/sec/ram/accessDenied.do",
			// 회원가입·정보수정 화면의 우편번호 찾기
			"/sym/ccm/zip/EgovCcmZipSearchPopup.do", "/sym/ccm/zip/EgovCcmZipSearchList.do",
			// 포털 메인화면, 사이트맵, 사용자별 바로가기 메뉴
			"/sym/mnu/mpm/EgovMainMenuHome.do", "/sym/mnu/stm/EgovSiteMapng.do",
			"/sym/mnu/bmm/selectBkmkMenuManageList.do",
			// 사용자가 자신의 장애를 신청·조회하는 목록(본인 여부는 컨트롤러에서 검사)
			"/sym/tbm/tbr/selectTroblReqstList.do"));

	/** 취약점 보고서가 일반 사용자 세션으로 열린다고 명시한 관리자 조회 URL */
	private static final List<String> REPORTED_URLS = Arrays.asList(
			"/sym/log/plg/SelectPrivacyLogList.do", "/sym/log/clg/SelectLoginLogList.do",
			"/sym/log/ulg/SelectUserLogList.do", "/sym/sym/srv/selectServerList.do",
			"/sym/sym/srv/selectServerEqpmnList.do", "/sym/sym/nwk/selectNtwrkList.do",
			"/utl/sys/rsc/loginSessionView.do", "/sym/sym/bak/getBackupResultList.do",
			"/sec/rmt/EgovRoleList.do", "/sec/gmt/EgovGroupList.do", "/sec/ram/EgovAuthorRoleList.do",
			"/sec/ram/EgovAuthorList.do", "/sym/ccm/cca/SelectCcmCmmnCodeList.do");

	/** 관리자 전용 영역(/sym, /sec, /utl/sys) 밖에 있는 관리자 전용 URL(KVE-2026-3890, 3929 및 유사) */
	private static final Map<String, HttpMethod> ADMIN_URLS_ELSEWHERE = new TreeMap<>();
	static {
		for (String url : Arrays.asList("/uat/uap/selectLoginPolicyList.do", "/cop/tpl/selectTemplateInfs.do",
				"/uss/olp/mgt/EgovMeetingManageList.do",
				"/uss/ion/noi/selectNotificationList.do", "/dam/spe/req/listRequestOffer.do",
				"/uss/olh/qna/selectQnaAnswerList.do", "/uss/olp/cnm/CnsltAnswerListInqire.do")) {
			ADMIN_URLS_ELSEWHERE.put(url, HttpMethod.GET);
		}
		for (String url : Arrays.asList("/cop/tpl/selectTemplateInf.do", "/cop/tpl/insertTemplateInf.do",
				"/cop/tpl/addTemplateInf.do", "/cop/tpl/updateTemplateInf.do", "/cop/bbs/deleteTemplateInf.do")) {
			ADMIN_URLS_ELSEWHERE.put(url, HttpMethod.POST);
		}
	}

	@Autowired
	private WebApplicationContext webApplicationContext;

	private EgovUserDetailsService originalUserDetailsService;

	/** 컨텍스트의 컨트롤러·예외 처리기를 쓰되 인터셉터는 두지 않는 MockMvc */
	private MockMvc controllerMvc;

	@BeforeEach
	void rememberUserDetailsService() {
		originalUserDetailsService = new EgovUserDetailsHelper().getEgovUserDetailsService();
	}

	@BeforeEach
	void buildControllerMvc() {
		Object[] controllers = webApplicationContext.getBeansWithAnnotation(Controller.class).values().toArray();
		List<HandlerExceptionResolver> resolvers = new ArrayList<>(
				webApplicationContext.getBeansOfType(HandlerExceptionResolver.class).values());
		controllerMvc = MockMvcBuilders.standaloneSetup(controllers)
				.setHandlerExceptionResolvers(resolvers)
				.setViewResolvers(new InternalResourceViewResolver("/WEB-INF/jsp/", ".jsp"))
				.build();
	}

	@AfterEach
	void restoreUserDetailsService() {
		new EgovUserDetailsHelper().setEgovUserDetailsService(originalUserDetailsService);
	}

	private static void loginAs(String... authorities) {
		LoginVO user = new LoginVO();
		user.setId("authz-test");
		user.setUniqId("USRCNFRM_AUTHZ_TEST");
		user.setUserSe("GNR");
		new EgovUserDetailsHelper().setEgovUserDetailsService(new EgovUserDetailsService() {

			@Override
			public Object getAuthenticatedUser() {
				return user;
			}

			@Override
			public List<String> getAuthorities() {
				return Arrays.asList(authorities);
			}

			@Override
			public Boolean isAuthenticated() {
				return Boolean.TRUE;
			}
		});
	}

	/** 관리자 전용 영역의 URL → 그 URL 이 받는 HTTP 메서드(제한이 없으면 GET) */
	private Map<String, HttpMethod> adminUrls() {
		Map<String, HttpMethod> urls = new TreeMap<>();
		for (RequestMappingHandlerMapping mapping : webApplicationContext
				.getBeansOfType(RequestMappingHandlerMapping.class).values()) {
			for (Map.Entry<RequestMappingInfo, HandlerMethod> entry : mapping.getHandlerMethods().entrySet()) {
				Set<RequestMethod> methods = entry.getKey().getMethodsCondition().getMethods();
				HttpMethod method = methods.isEmpty() || methods.contains(RequestMethod.GET) ? HttpMethod.GET
						: HttpMethod.valueOf(methods.iterator().next().name());
				for (String url : entry.getKey().getPatternValues()) {
					boolean admin = ADMIN_PREFIXES.stream().anyMatch(url::startsWith);
					if (admin && !OPEN_TO_USERS.contains(url) && !url.contains("{") && !url.contains("*")) {
						urls.put(url, method);
					}
				}
			}
		}
		return urls;
	}

	/**
	 * 요청이 관리자 검사로 거부됐거나(403), 컨트롤러 메서드가 아예 호출되지 않았는지 확인한다.
	 *
	 * <p>필수 파라미터가 없는 요청은 관리자 검사(AOP)보다 앞선 인자 바인딩 단계에서 실패해 403 이 아닌 오류
	 * 화면으로 끝난다. 이때는 메서드에 @RequireAdmin 이 있는지를 본다. 어노테이션이 있는 메서드가 실제로
	 * 호출됐다면 ROLE_USER 는 반드시 403 이 되므로, 다른 예외로 끝났다는 것은 호출 전에 실패했다는 뜻이다.</p>
	 */
	private static boolean deniedOrNeverInvoked(MvcResult result) {
		if (result.getResponse().getStatus() == 403) {
			return true;
		}
		boolean failedBeforeInvocation = result.getResolvedException() != null;
		boolean requiresAdmin = result.getHandler() instanceof HandlerMethod
				&& ((HandlerMethod) result.getHandler()).hasMethodAnnotation(RequireAdmin.class);
		return failedBeforeInvocation && requiresAdmin;
	}

	private int status(String url, HttpMethod method) throws Exception {
		return controllerMvc.perform(MockMvcRequestBuilders.request(method, url)).andReturn().getResponse().getStatus();
	}

	@Test
	void 일반_사용자는_관리자_전용_URL_전체에서_403_으로_거부된다() throws Exception {
		Map<String, HttpMethod> urls = adminUrls();
		assertTrue(urls.size() > 300, "관리자 전용 URL 을 핸들러 매핑에서 읽지 못했다: " + urls.size());

		loginAs("ROLE_USER");

		Set<String> notDenied = new TreeSet<>();
		for (Map.Entry<String, HttpMethod> entry : urls.entrySet()) {
			MvcResult result = controllerMvc
					.perform(MockMvcRequestBuilders.request(entry.getValue(), entry.getKey())).andReturn();
			if (!deniedOrNeverInvoked(result)) {
				Exception ex = result.getResolvedException();
				notDenied.add(entry.getValue() + " " + entry.getKey() + " -> " + result.getResponse().getStatus()
						+ (ex == null ? "" : " (" + ex.getClass().getSimpleName() + ")"));
			}
		}

		assertEquals(Collections.emptySet(), notDenied, "ROLE_USER 로 거부되지 않은 관리자 전용 URL");
	}

	@Test
	void 보고서가_명시한_조회_URL_은_일반_사용자에게_403_이다() throws Exception {
		loginAs("ROLE_USER");

		List<String> notDenied = new ArrayList<>();
		for (String url : REPORTED_URLS) {
			int status = status(url, HttpMethod.GET);
			if (status != 403) {
				notDenied.add(url + " -> " + status);
			}
		}

		assertEquals(Collections.emptyList(), notDenied);
	}

	@Test
	void 보고서가_명시한_조회_URL_은_관리자에게_열린다() throws Exception {
		loginAs("ROLE_USER", "ROLE_ADMIN");

		List<String> notOk = new ArrayList<>();
		for (String url : REPORTED_URLS) {
			int status = status(url, HttpMethod.GET);
			if (status != 200) {
				notOk.add(url + " -> " + status);
			}
		}

		assertEquals(Collections.emptyList(), notOk);
	}

	@Test
	void 일반_사용자에게_열어_둔_URL_은_관리자_검사에_걸리지_않는다() throws Exception {
		loginAs("ROLE_USER");

		for (String url : OPEN_TO_USERS) {
			if (url.equals("/sec/ram/accessDenied.do")) {
				// 접근 거부 안내 화면은 누구에게나 403 상태로 응답하는 것이 정상이다
				assertEquals(403, status(url, HttpMethod.GET), url);
				continue;
			}
			assertNotEquals(403, status(url, HttpMethod.GET), url);
		}
	}

	@Test
	void 관리자_영역_밖의_관리자_전용_URL_은_일반_사용자에게_403_이다() throws Exception {
		List<String> wrong = new ArrayList<>();
		for (Map.Entry<String, HttpMethod> entry : ADMIN_URLS_ELSEWHERE.entrySet()) {
			loginAs("ROLE_USER");
			int user = status(entry.getKey(), entry.getValue());
			if (user != 403) {
				wrong.add("ROLE_USER " + entry.getKey() + " -> " + user);
			}
			if (entry.getValue() == HttpMethod.GET) {
				loginAs("ROLE_USER", "ROLE_ADMIN");
				int admin = status(entry.getKey(), entry.getValue());
				if (admin != 200) {
					wrong.add("ROLE_ADMIN " + entry.getKey() + " -> " + admin);
				}
			}
		}
		assertEquals(Collections.emptyList(), wrong);
	}

	@Test
	void 일반_사용자는_게시판_등록화면과_게시판_생성이_거부된다() throws Exception {
		loginAs("ROLE_USER");
		assertEquals(403, status("/cop/bbs/insertBBSMasterView.do", HttpMethod.GET));
		assertEquals(403, status("/cop/bbs/insertBBSMaster.do", HttpMethod.POST));
	}

	@Test
	void 일반_사용자는_블로그와_같이_커뮤니티를_개설할_수_있다() throws Exception {
		loginAs("ROLE_USER");
		assertEquals(200, status("/cop/cmy/insertCommuMasterView.do", HttpMethod.GET));
		// 필수값이 없으므로 등록되지 않고 등록화면으로 돌아온다
		assertEquals(200, status("/cop/cmy/insertCommuMaster.do", HttpMethod.POST));
	}
}
