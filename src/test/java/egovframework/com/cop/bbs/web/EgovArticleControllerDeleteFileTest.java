package egovframework.com.cop.bbs.web;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;

import java.lang.reflect.Field;
import java.util.List;

import org.junit.jupiter.api.Test;
import org.springframework.ui.ModelMap;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.bbs.service.Board;
import egovframework.com.cop.bbs.service.BoardMaster;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.EgovArticleService;
import egovframework.com.test.EgovTestValidators;

/**
 * 게시물 삭제 시 첨부파일 정리 회귀 테스트.
 *
 * deleteArticle(Board)는 board.getAtchFileId()로 첨부그룹을 미사용 처리한다. 그런데 삭제 폼
 * (EgovArticleDetail.jsp의 formDelete)은 atchFileId를 전송하지 않아 요청 바인딩 값이 비어 있고,
 * 그대로 넘기면 서비스의 파일 정리 분기가 실행되지 않는다. 같은 컨트롤러의 updateBoardArticle은
 * 이미 "클라이언트가 전달한 atchFileId를 신뢰하지 않고 조회본의 값을 쓴다"로 조치돼 있다.
 */
class EgovArticleControllerDeleteFileTest {

	private static final String OWNER_UNIQ_ID = "USRCNFRM_00000000001";
	private static final String STORED_ATCH_FILE_ID = "FILE_000000000000123";

	/** deleteArticle에 실제로 전달된 Board를 기록하는 스텁. */
	private static final class StubService implements EgovArticleService {
		private final BoardVO stored;
		private Board deletedArg;
		private Board updatedArg;
		private Board resetArg;

		StubService(String atchFileId) {
			this.stored = new BoardVO();
			this.stored.setFrstRegisterId(OWNER_UNIQ_ID);
			this.stored.setNtcrId("writer");
			this.stored.setAtchFileId(atchFileId);
		}

		@Override
		public BoardVO selectArticleDetail(BoardVO boardVO) {
			throw new AssertionError("삭제 경로가 조회수를 올리는 selectArticleDetail 을 불렀다");
		}

		@Override
		public BoardVO selectArticleDetailNoCount(BoardVO boardVO) {
			return stored;
		}

		@Override
		public void increaseInqireCo(BoardVO boardVO) {
			throw new AssertionError("삭제 경로가 조회수를 올렸다");
		}

		@Override
		public void deleteArticle(Board board) {
			deletedArg = board;
		}

		@Override
		public java.util.Map<String, Object> selectArticleList(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public void insertArticleAndFiles(Board board,
				List<org.springframework.web.multipart.MultipartFile> files) {
			throw new UnsupportedOperationException();
		}

		@Override
		public void updateArticle(Board board) {
			updatedArg = board;
		}

		@Override
		public void updateArticleAndFiles(Board board,
				List<org.springframework.web.multipart.MultipartFile> files, String atchFileId) {
			throw new UnsupportedOperationException();
		}

		@Override
		public List<BoardVO> selectNoticeArticleList(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public java.util.Map<String, Object> selectGuestArticleList(BoardVO vo) {
			throw new UnsupportedOperationException();
		}

		@Override
		public BoardVO selectArticleCnOne(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public List<BoardVO> selectBlogNmList(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public java.util.Map<String, Object> selectBlogListManager(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public List<BoardVO> selectArticleDetailDefault(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public int selectArticleDetailDefaultCnt(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public List<BoardVO> selectArticleDetailCn(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}

		@Override
		public void updateGuestPassword(egovframework.com.cop.bbs.service.Board board) {
			resetArg = board;
		}

		@Override
		public void assertBoardOpen(String bbsId) {
		}

		@Override
		public int selectLoginUser(BoardVO boardVO) {
			throw new UnsupportedOperationException();
		}
	}

	private static void bindLoginUser(String uniqId) {
		LoginVO login = new LoginVO();
		login.setUniqId(uniqId);
		login.setId(uniqId);
		EgovUserDetailsService stub = new EgovUserDetailsService() {
			@Override
			public Object getAuthenticatedUser() {
				return login;
			}

			@Override
			public List<String> getAuthorities() {
				return egovframework.com.test.EgovTestCollections.listOf();
			}

			@Override
			public Boolean isAuthenticated() {
				return Boolean.TRUE;
			}
		};
		new EgovUserDetailsHelper().setEgovUserDetailsService(stub);
	}

	private static EgovArticleController controllerWith(StubService service) throws Exception {
		EgovArticleController controller = EgovTestValidators.noOp(new EgovArticleController());
		Field f = EgovArticleController.class.getDeclaredField("egovArticleService");
		f.setAccessible(true);
		f.set(controller, service);
		return controller;
	}

	private static BoardVO searchVO() {
		BoardVO boardVO = new BoardVO();
		boardVO.setNttId(1L);
		boardVO.setBbsId("BBSMSTR_000000000001");
		boardVO.setBlogAt("");
		return boardVO;
	}

	@Test
	void deleteBoardArticleCleansUpTheAttachmentGroupRecordedOnTheServer() throws Exception {
		StubService service = new StubService(STORED_ATCH_FILE_ID);
		EgovArticleController controller = controllerWith(service);
		bindLoginUser(OWNER_UNIQ_ID);

		// 삭제 폼은 atchFileId를 전송하지 않으므로 요청 바인딩 값은 비어 있다.
		Board board = new Board();
		board.setNttId(1L);
		board.setBbsId("BBSMSTR_000000000001");

		controller.deleteBoardArticle(null, searchVO(), board, new BoardMaster(), new ModelMap(), new org.springframework.web.servlet.mvc.support.RedirectAttributesModelMap());

		assertEquals(STORED_ATCH_FILE_ID, service.deletedArg.getAtchFileId(),
				"삭제 시 첨부그룹 정리는 폼이 보내지 않는 요청값이 아니라 서버에 저장된 atchFileId로 이뤄져야 한다.");
	}

	@Test
	void deleteBoardArticleLeavesTheAttachmentIdEmptyWhenThePostHasNoAttachment() throws Exception {
		StubService service = new StubService("");
		EgovArticleController controller = controllerWith(service);
		bindLoginUser(OWNER_UNIQ_ID);

		Board board = new Board();
		board.setNttId(1L);
		board.setBbsId("BBSMSTR_000000000001");

		controller.deleteBoardArticle(null, searchVO(), board, new BoardMaster(), new ModelMap(), new org.springframework.web.servlet.mvc.support.RedirectAttributesModelMap());

		assertEquals("", service.deletedArg.getAtchFileId(),
				"첨부가 없는 게시물은 빈 값이 그대로 넘어가 서비스의 정리 분기를 건너뛰어야 한다.");
	}

	/** 저장된 비밀번호가 stored 인 방명록 글을 작성자가 password 로 수정·삭제한다. */
	private static StubService editAndDeleteGuest(String stored, String password) throws Exception {
		StubService service = new StubService("");
		service.stored.setPassword(stored);
		EgovArticleController controller = controllerWith(service);
		Field f = EgovArticleController.class.getDeclaredField("egovMessageSource");
		f.setAccessible(true);
		f.set(controller, new egovframework.com.cmm.EgovMessageSource() {
			@Override
			public String getMessage(String code) {
				return code;
			}
		});
		bindLoginUser(OWNER_UNIQ_ID);

		Board board = new Board();
		board.setNttId(1L);
		board.setBbsId("BBSMSTR_000000000001");
		board.setPassword(password);
		controller.updateGuestArticle(null, searchVO(), board,
				new org.springframework.validation.BeanPropertyBindingResult(board, "board"), new ModelMap());
		controller.deleteGuestList(null, searchVO(), board, new ModelMap());
		return service;
	}

	@Test
	void guestArticleWithoutPasswordIsEditableWhenTheDatabaseStoresEmptyAsNull() throws Exception {
		for (String stored : new String[] { null, "" }) {
			StubService service = editAndDeleteGuest(stored, "");
			assertNotNull(service.updatedArg, "비밀번호 없이 쓴 방명록 글은 작성자가 수정할 수 있어야 한다.");
			assertNotNull(service.deletedArg, "비밀번호 없이 쓴 방명록 글은 작성자가 삭제할 수 있어야 한다.");
		}
	}

	@Test
	void guestArticleWithPasswordStillNeedsTheSamePassword() throws Exception {
		for (String wrong : new String[] { null, "", "other" }) {
			StubService service = editAndDeleteGuest("secret", wrong);
			assertNull(service.updatedArg);
			assertNull(service.deletedArg);
		}
		assertNotNull(editAndDeleteGuest("secret", "secret").deletedArg);
	}

	@Test
	void guestPasswordIsStoredHashedAndVerified() throws Exception {
		String stored = EgovGuestPassword.encode("secret");
		assertEquals(false, stored.contains("secret"), "비밀번호를 평문으로 저장하면 안 된다.");
		assertEquals(true, stored.length() <= 200);
		assertEquals(false, stored.equals(EgovGuestPassword.encode("secret")), "같은 비밀번호라도 저장값은 달라야 한다.");
		assertEquals("", EgovGuestPassword.encode(""));
		for (String wrong : new String[] { null, "", "other", stored }) {
			StubService service = editAndDeleteGuest(stored, wrong);
			assertNull(service.updatedArg);
			assertNull(service.deletedArg);
		}
		StubService service = editAndDeleteGuest(stored, "secret");
		assertNotNull(service.updatedArg);
		assertNotNull(service.deletedArg);
	}

	@Test
	void passwordGuestArticleCannotBeChangedThroughTheOrdinaryArticleUrls() throws Exception {
		StubService service = new StubService("");
		service.stored.setPassword(EgovGuestPassword.encode("secret"));
		EgovArticleController controller = controllerWith(service);
		bindLoginUser(OWNER_UNIQ_ID);
		Board board = new Board();

		org.junit.jupiter.api.Assertions.assertThrows(egovframework.com.cmm.exception.EgovAccessDeniedException.class,
				() -> controller.deleteBoardArticle(null, searchVO(), board, new BoardMaster(), new ModelMap(),
						new org.springframework.web.servlet.mvc.support.RedirectAttributesModelMap()));
		org.junit.jupiter.api.Assertions.assertThrows(egovframework.com.cmm.exception.EgovAccessDeniedException.class,
				() -> controller.updateBoardArticle(null, searchVO(), new BoardMaster(), board,
						new org.springframework.validation.BeanPropertyBindingResult(board, "board"), new ModelMap(),
						new org.springframework.web.servlet.mvc.support.RedirectAttributesModelMap()));
		assertNull(service.deletedArg);
	}

	/** 로그인 비밀번호가 "login" 인 작성자가 방명록 글의 비밀번호를 재설정한다. */
	private static String resetGuestPassword(StubService service, String uniqId, String account, String newPassword)
			throws Exception {
		EgovArticleController controller = controllerWith(service);
		for (Object[] field : new Object[][] { { "egovMessageSource", new egovframework.com.cmm.EgovMessageSource() {
			@Override
			public String getMessage(String code) {
				return code;
			}
		} }, { "loginService", java.lang.reflect.Proxy.newProxyInstance(EgovArticleController.class.getClassLoader(),
				new Class<?>[] { egovframework.com.uat.uia.service.EgovLoginService.class }, (proxy, method, args) -> {
					assertEquals("actionLogin", method.getName());
					LoginVO vo = (LoginVO) args[0];
					LoginVO result = new LoginVO();
					if ("login".equals(vo.getPassword())) {
						result.setUniqId(vo.getId());
					}
					return result;
				}) } }) {
			Field f = EgovArticleController.class.getDeclaredField((String) field[0]);
			f.setAccessible(true);
			f.set(controller, field[1]);
		}
		bindLoginUser(uniqId);
		ModelMap model = new ModelMap();
		controller.resetGuestArticlePassword(searchVO(), account, newPassword, model);
		return ((String) model.get("msg")).replace("comCopBbs.articleVO.guest.password.reset.", "");
	}

	private static StubService passwordGuest(String owner) {
		StubService service = new StubService("");
		service.stored.setFrstRegisterId(owner);
		service.stored.setPassword(EgovGuestPassword.encode("forgotten"));
		return service;
	}

	@Test
	void ownerResetsGuestPasswordWithTheLoginPassword() throws Exception {
		String owner = "USRCNFRM_RESETTEST001";
		StubService service = passwordGuest(owner);
		assertEquals("required", resetGuestPassword(service, owner, "", "new"));
		assertEquals("required", resetGuestPassword(service, owner, "login", ""));
		assertEquals("required", resetGuestPassword(service, owner, "login", new String(new char[201])));
		assertEquals("accountMismatch", resetGuestPassword(service, owner, "wrong", "new"));
		assertNull(service.resetArg);
		assertEquals("done", resetGuestPassword(service, owner, "login", "new"));
		assertEquals(true, EgovGuestPassword.isEncoded(service.resetArg.getPassword()));
		assertEquals(true, EgovGuestPassword.matches("new", service.resetArg.getPassword()));
		assertEquals(false, EgovGuestPassword.matches("forgotten", service.resetArg.getPassword()));
	}

	@Test
	void guestPasswordResetIsLimitedToTheOwnerAndToFiveAttempts() throws Exception {
		String owner = "USRCNFRM_RESETTEST002";
		org.junit.jupiter.api.Assertions.assertThrows(egovframework.com.cmm.exception.EgovAccessDeniedException.class,
				() -> resetGuestPassword(passwordGuest(OWNER_UNIQ_ID), owner, "login", "new"));
		StubService service = passwordGuest(owner);
		for (int i = 0; i < 5; i++) {
			assertEquals("accountMismatch", resetGuestPassword(service, owner, "wrong", "new"));
		}
		assertEquals("tooMany", resetGuestPassword(service, owner, "login", "new"));
		assertNull(service.resetArg);
	}

	@Test
	void guestArticleWithoutPasswordHasNothingToReset() throws Exception {
		String owner = "USRCNFRM_RESETTEST003";
		StubService service = passwordGuest(owner);
		service.stored.setPassword(null);
		org.junit.jupiter.api.Assertions.assertThrows(egovframework.com.cmm.exception.EgovAccessDeniedException.class,
				() -> resetGuestPassword(service, owner, "login", "new"));
	}
}
