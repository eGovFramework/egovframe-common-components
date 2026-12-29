package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ExtendedModelMap;
import org.springframework.validation.BeanPropertyBindingResult;
import org.springframework.validation.BindingResult;
import org.springframework.web.servlet.ModelAndView;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.service.EgovCmmUseService;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.bbs.service.BoardMaster;
import egovframework.com.cop.bbs.service.BoardMasterVO;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.EgovArticleService;
import egovframework.com.cop.bbs.service.EgovBBSMasterService;
import egovframework.com.cop.bbs.web.EgovArticleController;
import egovframework.com.cop.bbs.web.EgovBBSMasterController;
import egovframework.com.cop.cmy.service.CommunityUserVO;
import egovframework.com.cop.cmy.service.EgovCommuManageService;
import egovframework.com.cop.smt.lsm.service.LeaderSchdulVO;
import egovframework.com.cop.smt.lsm.service.LeaderSttusVO;
import egovframework.com.cop.smt.lsm.web.EgovLeaderSchdulController;
import egovframework.com.test.EgovTestValidators;

/**
 * KISA 보안취약점 조치(KVE-2026-3891, 3929) 회귀 테스트 - 컨트롤러.
 */
class Kve261217ControllerTest {

	private static final String ME = "USRCNFRM_ME000000001";
	private static final String MY_BLOG = "BLOG_MINE00000000001";
	private static final String MY_COMMUNITY = "CMMNTY_MINE000000001";

	private final List<BoardMaster> inserted = new ArrayList<>();
	private EgovUserDetailsService savedUserDetailsService;

	@BeforeEach
	void saveUser() {
		savedUserDetailsService = new EgovUserDetailsHelper().getEgovUserDetailsService();
	}

	@AfterEach
	void restoreUser() {
		new EgovUserDetailsHelper().setEgovUserDetailsService(savedUserDetailsService);
	}

	private static void login(boolean authenticated, String userSe, String... authorities) {
		LoginVO login = new LoginVO();
		login.setUniqId(ME);
		login.setId("myLoginId");
		login.setUserSe(userSe);
		new EgovUserDetailsHelper().setEgovUserDetailsService(new EgovUserDetailsService() {
			@Override
			public Object getAuthenticatedUser() {
				return authenticated ? login : null;
			}

			@Override
			public List<String> getAuthorities() {
				return authenticated ? Arrays.asList(authorities) : Collections.<String>emptyList();
			}

			@Override
			public Boolean isAuthenticated() {
				return authenticated;
			}
		});
	}

	private interface Answer {
		Object of(String method, Object[] args);
	}

	@SuppressWarnings("unchecked")
	private static <T> T stub(Class<T> type, Answer answer) {
		return (T) Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[] { type },
				(proxy, method, args) -> answer.of(method.getName(), args));
	}

	// ------------------------------------------------------------ KVE-2026-3929 게시판 생성

	private EgovBBSMasterController boardController() {
		EgovBBSMasterController controller = EgovTestValidators.noOp(new EgovBBSMasterController());
		ReflectionTestUtils.setField(controller, "egovBBSMasterService", stub(EgovBBSMasterService.class, (m, a) -> {
			if ("insertBBSMasterInf".equals(m)) {
				inserted.add((BoardMaster) a[0]);
			}
			return null;
		}));
		ReflectionTestUtils.setField(controller, "egovArticleService", stub(EgovArticleService.class, (m, a) -> {
			BoardVO owner = (BoardVO) a[0];
			return MY_BLOG.equals(owner.getBlogId()) && ME.equals(owner.getFrstRegisterId()) ? 1 : 0;
		}));
		ReflectionTestUtils.setField(controller, "egovCommuManageService", stub(EgovCommuManageService.class, (m, a) -> {
			CommunityUserVO user = (CommunityUserVO) a[0];
			return MY_COMMUNITY.equals(user.getCmmntyId()) && ME.equals(user.getEmplyrId());
		}));
		ReflectionTestUtils.setField(controller, "cmmUseService",
				stub(EgovCmmUseService.class, (m, a) -> Collections.emptyList()));
		return controller;
	}

	private static BoardMasterVO board(String blogAt, String blogId, String cmmntyId) {
		BoardMasterVO vo = new BoardMasterVO();
		vo.setBlogAt(blogAt);
		vo.setBlogId(blogId);
		vo.setCmmntyId(cmmntyId);
		vo.setOption("");
		return vo;
	}

	private String insert(BoardMasterVO board, boolean invalid) {
		BindingResult result = new BeanPropertyBindingResult(board, "boardMasterVO");
		if (invalid) {
			result.reject("errors.required");
		}
		return boardController().insertBBSMaster(board, board, result, new ExtendedModelMap());
	}

	private void assertBoardDenied(BoardMasterVO board) {
		assertThrows(EgovAccessDeniedException.class, () -> insert(board, false));
		assertThrows(EgovAccessDeniedException.class, () -> insert(board, true), "입력값 오류보다 권한 검사가 먼저여야 한다.");
		assertThrows(EgovAccessDeniedException.class,
				() -> boardController().insertBBSMasterView(board, new ExtendedModelMap()));
		assertTrue(inserted.isEmpty(), "거부된 요청은 게시판을 만들지 않아야 한다.");
	}

	@Test
	void normalUserCannotCreateBoard() {
		login(true, "GNR", "ROLE_USER");
		assertBoardDenied(board(null, null, null));
		assertBoardDenied(board("N", "", ""));
		// 남의 커뮤니티·블로그
		assertBoardDenied(board("N", "", "CMMNTY_OTHER00000001"));
		assertBoardDenied(board("Y", "BLOG_OTHER0000000001", ""));
		// 내 블로그 ID 를 넣어도 blogAt 이 Y 가 아니면 일반 게시판이다
		assertBoardDenied(board("N", MY_BLOG, ""));
	}

	@Test
	void anonymousCannotCreateBoard() {
		login(false, null);
		assertBoardDenied(board("N", "", MY_COMMUNITY));
		assertBoardDenied(board("Y", MY_BLOG, ""));
	}

	@Test
	void adminCreatesBoard() {
		login(true, "USR", "ROLE_ADMIN");
		assertEquals("forward:/cop/bbs/selectBBSMasterInfs.do", insert(board(null, null, null), false));
		assertEquals(1, inserted.size());
		assertEquals(ME, inserted.get(0).getFrstRegisterId());
		assertEquals("N", inserted.get(0).getBlogAt());
		assertEquals("egovframework/com/cop/bbs/EgovBBSMasterRegist",
				boardController().insertBBSMasterView(board(null, null, null), new ExtendedModelMap()));
	}

	@Test
	void communityManagerCreatesBoardOnlyInOwnCommunity() {
		login(true, "GNR", "ROLE_USER");
		assertEquals("forward:/cop/bbs/selectBBSMasterInfs.do",
				insert(board("N", "BLOG_OTHER0000000001", MY_COMMUNITY), false));
		assertEquals(MY_COMMUNITY, inserted.get(0).getCmmntyId());
		assertEquals("", inserted.get(0).getBlogId(), "확인하지 않은 남의 블로그 ID 가 저장되면 안 된다.");
	}

	@Test
	void blogOwnerCreatesCategoryOnlyInOwnBlog() {
		login(true, "GNR", "ROLE_USER");
		assertEquals("forward:/cop/bbs/selectArticleBlogList.do",
				insert(board("Y", MY_BLOG, "CMMNTY_OTHER00000001"), false));
		assertEquals(MY_BLOG, inserted.get(0).getBlogId());
		assertEquals("", inserted.get(0).getCmmntyId(), "확인하지 않은 남의 커뮤니티 ID 가 저장되면 안 된다.");
	}

	// ------------------------------------------------------------ KVE-2026-3929 유사: 간부일정·간부상태

	@Test
	void normalMemberCannotUseLeaderSchedule() {
		login(true, "GNR", "ROLE_USER");
		EgovLeaderSchdulController controller = EgovTestValidators.noOp(new EgovLeaderSchdulController());
		LeaderSchdulVO schdul = new LeaderSchdulVO();
		LeaderSttusVO sttus = new LeaderSttusVO();
		BindingResult result = new BeanPropertyBindingResult(schdul, "leaderSchdulVO");
		ExtendedModelMap model = new ExtendedModelMap();
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectLeaderSchdulList(schdul, model));
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectLeaderSchdulMonthList(schdul, model));
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectLeaderSchdulWeekList(schdul, model));
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectLeaderSchdulDailyList(schdul, model));
		assertThrows(EgovAccessDeniedException.class, () -> controller.selectLeaderSchdul(schdul, model));
		assertThrows(EgovAccessDeniedException.class, () -> controller.insertLeaderSchdul(schdul, result, model));
		assertThrows(EgovAccessDeniedException.class, () -> controller.insertLeaderSttus(sttus, result, model));
	}

	// ------------------------------------------------------------ KVE-2026-3891 블로그 상세

	@Test
	void blogDetailWithoutReadableArticleDoesNotFail() throws Exception {
		login(true, "GNR", "ROLE_USER");
		EgovArticleController controller = EgovTestValidators.noOp(new EgovArticleController());
		ReflectionTestUtils.setField(controller, "egovArticleService", stub(EgovArticleService.class, (m, a) -> {
			if ("selectArticleDetailDefault".equals(m)) {
				return new ArrayList<BoardVO>();
			}
			return "selectArticleDetailDefaultCnt".equals(m) ? (Object) 0 : null;
		}));
		ReflectionTestUtils.setField(controller, "propertyService", stub(EgovPropertyService.class, (m, a) -> 10));

		ModelAndView mav = controller.selectArticleBlogDetail(new BoardVO(), new ExtendedModelMap());
		Map<String, Object> model = new HashMap<>(mav.getModel());
		assertNotNull(model.get("blogCnOne"));
		assertEquals("", ((BoardVO) model.get("blogCnOne")).getNttCn());
		assertFalse(model.containsKey("error"));
	}
}
