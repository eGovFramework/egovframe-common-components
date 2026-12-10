package egovframework.com.cop.ems.web;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ModelMap;

import egovframework.com.cmm.ComDefaultVO;
import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.ems.service.EgovSndngMailDtlsService;
import egovframework.com.cop.ems.service.SndngMailSearchVO;
import egovframework.com.cop.ems.service.impl.EgovSndngMailDtlsServiceImpl;
import egovframework.com.cop.ems.service.impl.SndngMailDtlsDAO;
import egovframework.com.cop.ems.service.SndngMailVO;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) 회귀 테스트.
 *
 * <p>발송메일 목록(/cop/ems/selectSndngMailList.do)은 상세 조회와 같은 경계를 따른다.
 * 로그인하지 않으면 거부하고, 관리자가 아니면 본인(로그인 ID)이 보낸 메일로만 조회 범위를 정한다.
 * 조회 범위는 요청값이 아니라 로그인 정보에서만 나온다.</p>
 */
class EgovSndngMailDtlsControllerListScopeTest {

	private final List<SndngMailSearchVO> listCalls = new ArrayList<>();
	private final List<SndngMailSearchVO> countCalls = new ArrayList<>();

	@AfterEach
	void clearAuthenticatedUser() {
		new EgovUserDetailsHelper().setEgovUserDetailsService(null);
	}

	private void login(String id, String... authorities) {
		EgovUserDetailsService stub = (EgovUserDetailsService) Proxy.newProxyInstance(
				EgovUserDetailsService.class.getClassLoader(), new Class<?>[] { EgovUserDetailsService.class },
				(proxy, method, args) -> {
					switch (method.getName()) {
					case "isAuthenticated":
						return id != null;
					case "getAuthenticatedUser":
						if (id == null) {
							return null;
						}
						LoginVO loginVO = new LoginVO();
						loginVO.setId(id);
						loginVO.setUniqId("USRCNFRM_" + id);
						return loginVO;
					case "getAuthorities":
						return id == null ? Collections.emptyList() : Arrays.asList(authorities);
					default:
						return null;
					}
				});
		new EgovUserDetailsHelper().setEgovUserDetailsService(stub);
	}

	private EgovSndngMailDtlsController controller() {
		EgovSndngMailDtlsService service = (EgovSndngMailDtlsService) Proxy.newProxyInstance(
				EgovSndngMailDtlsService.class.getClassLoader(), new Class<?>[] { EgovSndngMailDtlsService.class },
				(proxy, method, args) -> {
					switch (method.getName()) {
					case "selectSndngMailList":
						listCalls.add((SndngMailSearchVO) args[0]);
						return new ArrayList<SndngMailVO>();
					case "selectSndngMailListTotCnt":
						countCalls.add((SndngMailSearchVO) args[0]);
						return 0;
					default:
						return null;
					}
				});
		EgovPropertyService properties = (EgovPropertyService) Proxy.newProxyInstance(
				EgovPropertyService.class.getClassLoader(), new Class<?>[] { EgovPropertyService.class },
				(proxy, method, args) -> "getInt".equals(method.getName()) ? Integer.valueOf(10) : null);

		EgovSndngMailDtlsController controller = new EgovSndngMailDtlsController();
		ReflectionTestUtils.setField(controller, "sndngMailDtlsService", service);
		ReflectionTestUtils.setField(controller, "propertiesService", properties);
		ReflectionTestUtils.setField(controller, "egovMessageSource", new EgovMessageSource() {
			@Override
			public String getMessage(String code) {
				return code;
			}
		});
		return controller;
	}

	/** 신고서의 요청: searchCondition=2(본문 검색) 과 임시 비밀번호 접두어 */
	private ComDefaultVO reportedRequest() {
		ComDefaultVO searchVO = new ComDefaultVO();
		searchVO.setSearchCondition("2");
		searchVO.setSearchKeyword("고객님의 임시 비밀번호는 a");
		return searchVO;
	}

	@Test
	void anonymousIsDeniedAndNothingIsQueried() {
		login(null);

		assertThrows(EgovAccessDeniedException.class,
				() -> controller().selectSndngMailList(reportedRequest(), new ModelMap()));
		assertTrue(listCalls.isEmpty());
		assertTrue(countCalls.isEmpty());
	}

	@Test
	void memberSeesOnlyMailsSentByThemself() {
		login("attacker01", "ROLE_USER");

		controller().selectSndngMailList(reportedRequest(), new ModelMap());

		assertEquals(1, listCalls.size());
		assertEquals(1, countCalls.size());
		for (SndngMailSearchVO scope : Arrays.asList(listCalls.get(0), countCalls.get(0))) {
			assertFalse(scope.isAdminSearch(), "일반회원은 전체 조회가 아니어야 한다.");
			assertEquals("attacker01", scope.getDsptchPerson(), "조회 범위는 로그인 ID 여야 한다.");
			assertEquals("2", scope.getSearchCondition());
			assertEquals("고객님의 임시 비밀번호는 a", scope.getSearchKeyword());
		}
	}

	@Test
	void adminSeesAll() {
		login("admin", "ROLE_USER", "ROLE_ADMIN");

		controller().selectSndngMailList(new ComDefaultVO(), new ModelMap());

		assertTrue(listCalls.get(0).isAdminSearch());
		assertTrue(countCalls.get(0).isAdminSearch());
	}

	/** 조회 범위가 정해지지 않은 호출은 DAO 까지 가지 않는다(전체 조회로 떨어지지 않는다). */
	@Test
	void serviceDoesNotQueryWithoutScope() {
		List<String> daoCalls = new ArrayList<>();
		SndngMailDtlsDAO dao = new SndngMailDtlsDAO() {
			@Override
			public List<SndngMailVO> selectSndngMailList(SndngMailSearchVO vo) {
				daoCalls.add("list");
				return new ArrayList<>();
			}

			@Override
			public int selectSndngMailListTotCnt(SndngMailSearchVO vo) {
				daoCalls.add("count");
				return 99;
			}
		};
		EgovSndngMailDtlsServiceImpl service = new EgovSndngMailDtlsServiceImpl();
		ReflectionTestUtils.setField(service, "sndngMailDtlsDAO", dao);

		SndngMailSearchVO noScope = new SndngMailSearchVO();
		assertTrue(service.selectSndngMailList(noScope).isEmpty());
		assertEquals(0, service.selectSndngMailListTotCnt(noScope));
		noScope.setDsptchPerson("  ");
		assertTrue(service.selectSndngMailList(noScope).isEmpty());
		assertTrue(daoCalls.isEmpty());

		SndngMailSearchVO owner = new SndngMailSearchVO();
		owner.setDsptchPerson("attacker01");
		service.selectSndngMailList(owner);
		assertEquals(99, service.selectSndngMailListTotCnt(owner));
		assertEquals(Arrays.asList("list", "count"), daoCalls);
	}
}
