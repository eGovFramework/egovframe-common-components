package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;

import javax.sql.DataSource;

import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ContextConfiguration;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ExtendedModelMap;
import org.springframework.validation.BeanPropertyBindingResult;
import org.springframework.validation.BindingResult;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.exception.EgovClosedCommunityException;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.impl.EgovArticleDAO;
import egovframework.com.cop.bbs.service.impl.EgovArticleServiceImpl;
import egovframework.com.cop.cmy.service.CommunityUserVO;
import egovframework.com.cop.cmy.service.CommunityVO;
import egovframework.com.cop.cmy.service.impl.EgovCommuManageDAO;
import egovframework.com.cop.cmy.service.impl.EgovCommuManageServiceImpl;
import egovframework.com.cop.cmy.service.impl.EgovCommuMasterDAO;
import egovframework.com.cop.cmy.service.impl.EgovCommuMasterServiceImpl;
import egovframework.com.cop.cmy.web.EgovCommuManageController;
import egovframework.com.cop.cmy.web.EgovCommuMasterController;
import egovframework.com.test.EgovTestAbstractDAO;
import egovframework.com.test.EgovTestValidators;

/**
 * 커뮤니티 개설 통제 회귀 테스트 - 실제 DB. 블로그 개설과 같은 기준(로그인, 계정당 1개, 개설자만 운영자)인지 확인한다.
 */
// OwnerScopedListMapperTest 와 같은 컨텍스트를 쓴다(DB 연결 수를 늘리지 않기 위해).
@ContextConfiguration(classes = { EgovTestAbstractDAO.class, OwnerScopedListMapperTest.class, })
public class Kve261217CommunityTest extends EgovTestAbstractDAO {

	private static final String MEMBER = "USRCNFRM_CMYTEST0001";
	private static final String OTHER = "USRCNFRM_CMYTEST0002";
	private static final String LOGIN_PAGE = "redirect:/uat/uia/egovLoginUsr.do";
	private static final String LIST = "forward:/cop/cmy/selectCommuMasterList.do";
	private static final String FORM = "egovframework/com/cop/cmy/EgovCommuMasterRegist";

	@Autowired
	@Qualifier("egov.dataSource")
	private DataSource dataSource;
	@Autowired
	@Qualifier("egov.sqlSession")
	private org.apache.ibatis.session.SqlSessionFactory sqlSessionFactory;

	private JdbcTemplate jdbc;
	private EgovCommuMasterController controller;
	private EgovCommuManageController manageController;
	private EgovCommuManageServiceImpl manageService;
	private EgovUserDetailsService savedUserDetailsService;
	private int seq;

	@BeforeEach
	void setUp() {
		savedUserDetailsService = new EgovUserDetailsHelper().getEgovUserDetailsService();
		jdbc = new JdbcTemplate(dataSource);

		EgovCommuMasterDAO masterDAO = new EgovCommuMasterDAO();
		masterDAO.setSqlSessionFactory(sqlSessionFactory);
		EgovCommuManageDAO manageDAO = new EgovCommuManageDAO();
		manageDAO.setSqlSessionFactory(sqlSessionFactory);

		EgovCommuMasterServiceImpl service = new EgovCommuMasterServiceImpl();
		ReflectionTestUtils.setField(service, "egovCommuMasterDAO", masterDAO);
		ReflectionTestUtils.setField(service, "egovCommuManageDAO", manageDAO);
		ReflectionTestUtils.setField(service, "idgenService", java.lang.reflect.Proxy.newProxyInstance(
				getClass().getClassLoader(), new Class<?>[] { EgovIdGnrService.class },
				(proxy, method, args) -> "CMMNTY_KVETEST00000" + (++seq)));
		manageService = new EgovCommuManageServiceImpl();
		ReflectionTestUtils.setField(manageService, "egovCommuManageDao", manageDAO);
		ReflectionTestUtils.setField(manageService, "egovCommuMasterDao", masterDAO);

		manageController = new EgovCommuManageController();
		ReflectionTestUtils.setField(manageController, "egovCommuManageService", manageService);
		ReflectionTestUtils.setField(manageController, "egovCommuMasterService", service);
		ReflectionTestUtils.setField(manageController, "egovMessageSource", egovMessageSource);

		controller = EgovTestValidators.noOp(new EgovCommuMasterController());
		ReflectionTestUtils.setField(controller, "egovCommuMasterService", service);
		ReflectionTestUtils.setField(controller, "egovMessageSource", egovMessageSource);
	}

	@AfterEach
	void restoreUser() {
		new EgovUserDetailsHelper().setEgovUserDetailsService(savedUserDetailsService);
	}

	/** 수정화면 저장이 쓰는 사용여부 변경 규칙(개설자 본인과 관리자만)을 서비스에서 바로 확인한다 */
	private static void changeBlogUseAt(egovframework.com.cop.bbs.service.EgovBBSMasterService service, String blogId, String useAt) {
		egovframework.com.cmm.LoginVO user = egovframework.com.cmm.util.EgovAuthorizationHelper.assertLoginUser();
		try {
			service.updateBlogUseAt(blogId, useAt, user.getUniqId(), egovframework.com.cmm.util.EgovAuthorizationHelper.isAdmin());
		} catch (RuntimeException e) {
			throw e;
		} catch (Exception e) {
			throw new IllegalStateException(e);
		}
	}

	private void changeCommuUseAt(String cmmntyId, String useAt) {
		egovframework.com.cmm.LoginVO user = egovframework.com.cmm.util.EgovAuthorizationHelper.assertLoginUser();
		egovframework.com.cop.cmy.service.EgovCommuMasterService service = (egovframework.com.cop.cmy.service.EgovCommuMasterService) ReflectionTestUtils
				.getField(controller, "egovCommuMasterService");
		try {
			service.updateCommuUseAt(cmmntyId, useAt, user.getUniqId(), egovframework.com.cmm.util.EgovAuthorizationHelper.isAdmin());
		} catch (RuntimeException e) {
			throw e;
		} catch (Exception e) {
			throw new IllegalStateException(e);
		}
	}

	private static void login(String uniqId, String userSe, String... authorities) {
		LoginVO login = new LoginVO();
		login.setUniqId(uniqId);
		login.setUserSe(userSe);
		new EgovUserDetailsHelper().setEgovUserDetailsService(new EgovUserDetailsService() {
			@Override
			public Object getAuthenticatedUser() {
				return uniqId == null ? null : login;
			}

			@Override
			public List<String> getAuthorities() {
				return uniqId == null ? Collections.<String>emptyList() : Arrays.asList(authorities);
			}

			@Override
			public Boolean isAuthenticated() {
				return uniqId != null;
			}
		});
	}

	private String insert(ExtendedModelMap model, boolean invalid) {
		CommunityVO vo = new CommunityVO();
		vo.setCmmntyNm("kve-community");
		vo.setCmmntyIntrcn("intro");
		vo.setUseAt("Y");
		// 요청으로 보낸 개설자·ID 는 쓰이지 않아야 한다
		vo.setFrstRegisterId(OTHER);
		vo.setCmmntyId("CMMNTY_FORGED0000001");
		BindingResult result = new BeanPropertyBindingResult(vo, "commuMasterVO");
		if (invalid) {
			result.reject("errors.required");
		}
		return controller.insertCommuMaster(vo, vo, result, model);
	}

	private int count(String uniqId) {
		return jdbc.queryForObject("SELECT COUNT(*) FROM COMTNCMMNTY WHERE FRST_REGISTER_ID = ?", Integer.class, uniqId);
	}

	private boolean isManager(String cmmntyId, String uniqId) {
		CommunityUserVO user = new CommunityUserVO();
		user.setCmmntyId(cmmntyId);
		user.setEmplyrId(uniqId);
		return manageService.selectIsCommuAdmin(user);
	}

	@Test
	void anonymousIsSentToLogin() {
		login(null, null);
		ExtendedModelMap model = new ExtendedModelMap();
		assertEquals(LOGIN_PAGE, controller.selectCommuMasterList(new CommunityVO(), model));
		assertEquals(LOGIN_PAGE, controller.selectCommuMasterDetail(new CommunityVO(), model, null));
		assertEquals(LOGIN_PAGE, controller.insertCommuMasterView(new CommunityVO(), model));
		assertEquals(LOGIN_PAGE, insert(model, false));
		assertEquals(0, count(OTHER));
	}

	@Test
	void memberOpensOnlyOneCommunityAndManagesOnlyThat() {
		for (String userSe : new String[] { "GNR", "ENT" }) {
			String me = MEMBER.substring(0, MEMBER.length() - 3) + userSe;
			login(me, userSe, "ROLE_USER");
			assertEquals(FORM, controller.insertCommuMasterView(new CommunityVO(), new ExtendedModelMap()));

			assertEquals(FORM, insert(new ExtendedModelMap(), true));
			assertEquals(0, count(me));

			assertEquals(LIST, insert(new ExtendedModelMap(), false));
			assertEquals(1, count(me));
			assertEquals(0, count(OTHER), "요청으로 보낸 개설자 ID 가 저장되면 안 된다.");
			String cmmntyId = jdbc.queryForObject("SELECT CMMNTY_ID FROM COMTNCMMNTY WHERE FRST_REGISTER_ID = ?",
					String.class, me);
			assertTrue(isManager(cmmntyId, me));
			assertFalse(isManager(cmmntyId, OTHER));

			ExtendedModelMap model = new ExtendedModelMap();
			assertEquals(FORM, insert(model, false));
			assertEquals(egovMessageSource.getMessage("comCopCmy.validate.commuUserCheck"), model.get("message"));
			assertNotNull(model.get("message"));
			assertEquals(1, count(me));

			// 사용중지로 바꿔도 새로 개설할 수 없다(중지 → 개설 → 재사용으로 제한을 우회하는 경로)
			jdbc.update("UPDATE COMTNCMMNTY SET USE_AT = 'N' WHERE CMMNTY_ID = ?", cmmntyId);
			assertEquals(FORM, insert(new ExtendedModelMap(), false));
			assertEquals(1, count(me));
		}
	}

	private int memberCount(String cmmntyId, String uniqId) {
		return jdbc.queryForObject("SELECT COUNT(*) FROM COMTNCMMNTYUSER WHERE CMMNTY_ID = ? AND EMPLYR_ID = ?",
				Integer.class, cmmntyId, uniqId);
	}

	private Object remove(String cmmntyId, String target) {
		CommunityUserVO vo = new CommunityUserVO();
		vo.setCmmntyId(cmmntyId);
		vo.setEmplyrId(target);
		ExtendedModelMap model = new ExtendedModelMap();
		assertEquals("forward:/cop/cmy/selectCommuUserList.do", manageController.deleteCommuUser(vo, model));
		return model.get("returnMsg");
	}

	private Object release(String cmmntyId, String target) {
		CommunityUserVO vo = new CommunityUserVO();
		vo.setCmmntyId(cmmntyId);
		vo.setEmplyrId(target);
		ExtendedModelMap model = new ExtendedModelMap();
		assertEquals("forward:/cop/cmy/selectCommuUserList.do", manageController.deleteCommuUserAdmin(vo, model));
		return model.get("returnMsg");
	}

	@Test
	void founderCannotBeRemovedByAnotherManager() {
		login(MEMBER, "GNR", "ROLE_USER");
		assertEquals(LIST, insert(new ExtendedModelMap(), false));
		String cmmntyId = jdbc.queryForObject("SELECT CMMNTY_ID FROM COMTNCMMNTY WHERE FRST_REGISTER_ID = ?",
				String.class, MEMBER);
		String plain = "USRCNFRM_CMYTEST0003";
		for (String[] user : new String[][] { { OTHER, "Y" }, { plain, "N" } }) {
			jdbc.update("INSERT INTO COMTNCMMNTYUSER (CMMNTY_ID, EMPLYR_ID, MNGR_AT, SBSCRB_DE, MBER_STTUS, USE_AT,"
					+ " FRST_REGIST_PNTTM, FRST_REGISTER_ID) VALUES (?, ?, ?, NOW(), 'P', 'Y', NOW(), ?)",
					cmmntyId, user[0], user[1], user[0]);
		}

		login(OTHER, "GNR", "ROLE_USER");
		String denied = egovMessageSource.getMessage("comCopCmy.commuMain.deleteMember.info.admin");
		assertEquals(denied, remove(cmmntyId, MEMBER));
		assertEquals(denied, release(cmmntyId, MEMBER), "탈퇴신청이 거부될 때와 같은 메시지여야 한다.");
		// 개설자가 아닌 운영자도 자기 자신은 해제할 수 없다
		assertEquals(denied, release(cmmntyId, OTHER));
		assertEquals(denied, release(cmmntyId, OTHER.toLowerCase() + " "));
		assertTrue(isManager(cmmntyId, OTHER));
		remove(cmmntyId, MEMBER.toLowerCase());
		remove(cmmntyId, MEMBER + " ");
		assertEquals(1, memberCount(cmmntyId, MEMBER));
		assertTrue(isManager(cmmntyId, MEMBER));

		// 일반 가입자의 탈퇴 처리는 그대로 된다
		assertEquals(null, remove(cmmntyId, plain));
		assertEquals(0, memberCount(cmmntyId, plain));

		// 개설자가 아닌 운영자는 해제되고 거부 메시지가 없다
		login(MEMBER, "GNR", "ROLE_USER");
		assertEquals(null, release(cmmntyId, OTHER));
		assertFalse(isManager(cmmntyId, OTHER));
	}

	@Test
	void closedCommunityMainIsNotShown() {
		login(MEMBER, "GNR", "ROLE_USER");
		assertEquals(LIST, insert(new ExtendedModelMap(), false));
		CommunityVO vo = new CommunityVO();
		vo.setCmmntyId(jdbc.queryForObject("SELECT CMMNTY_ID FROM COMTNCMMNTY WHERE FRST_REGISTER_ID = ?",
				String.class, MEMBER));
		jdbc.update("UPDATE COMTNCMMNTY SET USE_AT = 'N' WHERE CMMNTY_ID = ?", vo.getCmmntyId());

		String closed = egovMessageSource.getMessage("comCopCmy.commuMain.closed");
		for (String uniqId : new String[] { MEMBER, OTHER }) {
			login(uniqId, "GNR", "ROLE_USER");
			ExtendedModelMap main = new ExtendedModelMap();
			assertEquals(LIST, manageController.selectCmmntyMain(vo, main, null));
			assertEquals(closed, main.get("message"));
			ExtendedModelMap contents = new ExtendedModelMap();
			assertEquals(LIST, manageController.selectCmmntyMainContents(vo, contents));
			assertEquals(closed, contents.get("message"));
		}
	}

	@Test
	void boardsOfClosedCommunityAreNotUsable() {
		login(MEMBER, "GNR", "ROLE_USER");
		assertEquals(LIST, insert(new ExtendedModelMap(), false));
		String cmmntyId = jdbc.queryForObject("SELECT CMMNTY_ID FROM COMTNCMMNTY WHERE FRST_REGISTER_ID = ?",
				String.class, MEMBER);
		String bbsId = "BBSMSTR_KVECLOSED001";
		jdbc.update("INSERT INTO COMTNBBSMASTER (BBS_ID, BBS_TY_CODE, BBS_NM, BBS_INTRCN, REPLY_POSBL_AT,"
				+ " FILE_ATCH_POSBL_AT, ATCH_POSBL_FILE_NUMBER, USE_AT, CMMNTY_ID, FRST_REGISTER_ID, FRST_REGIST_PNTTM)"
				+ " VALUES (?, 'BBST01', 'n', 'i', 'Y', 'N', 0, 'Y', ?, ?, NOW())", bbsId, cmmntyId, MEMBER);

		EgovArticleDAO articleDAO = new EgovArticleDAO();
		articleDAO.setSqlSessionFactory(sqlSessionFactory);
		EgovArticleServiceImpl articles = new EgovArticleServiceImpl();
		ReflectionTestUtils.setField(articles, "egovArticleDao", articleDAO);
		BoardVO vo = new BoardVO();
		vo.setBbsId(bbsId);
		vo.setNttId(1L);
		vo.setRecordCountPerPage(10);

		// 사용 중이면 열린다
		articles.assertBoardOpen(bbsId);
		assertEquals("0", articles.selectArticleList(vo).get("resultCnt"));
		// 커뮤니티에 속하지 않은 게시판·없는 게시판은 이 검사와 무관하다
		articles.assertBoardOpen("BBSMSTR_NOT_EXIST000");
		articles.assertBoardOpen(null);

		// 사용중지면 개설자 본인과 관리자도 조회·등록·수정·삭제할 수 없다
		jdbc.update("UPDATE COMTNCMMNTY SET USE_AT = 'N' WHERE CMMNTY_ID = ?", cmmntyId);
		// JDBC 로 바꾼 값이 같은 트랜잭션의 MyBatis 캐시에 가려지지 않게 한다
		new org.mybatis.spring.SqlSessionTemplate(sqlSessionFactory).clearCache();
		login(MEMBER, "USR", "ROLE_USER", "ROLE_ADMIN");
		for (org.junit.jupiter.api.function.Executable call : Arrays.<org.junit.jupiter.api.function.Executable>asList(
				() -> articles.assertBoardOpen(bbsId), () -> articles.selectArticleList(vo),
				() -> articles.selectNoticeArticleList(vo), () -> articles.selectGuestArticleList(vo),
				() -> articles.selectArticleDetail(vo), () -> articles.selectArticleDetailNoCount(vo),
				() -> articles.increaseInqireCo(vo), () -> articles.selectArticleCnOne(vo),
				() -> articles.selectArticleDetailDefault(vo), () -> articles.selectArticleDetailDefaultCnt(vo),
				() -> articles.selectArticleDetailCn(vo), () -> articles.insertArticleAndFiles(vo, null),
				() -> articles.updateArticle(vo), () -> articles.updateArticleAndFiles(vo, null, ""),
				() -> articles.deleteArticle(vo))) {
			assertThrows(EgovClosedCommunityException.class, call);
		}
	}

	@Test
	void closedBlogIsNotUsable() {
		String blogId = "BLOG_KVECLOSED00001";
		String bbsId = "BBSMSTR_KVECLOSED002";
		jdbc.update("INSERT INTO COMTNBLOG (BLOG_ID, BLOG_NM, BLOG_INTRCN, REGIST_SE_CODE, USE_AT, FRST_REGISTER_ID,"
				+ " FRST_REGIST_PNTTM, BBS_ID, BLOG_AT) VALUES (?, 'n', 'i', 'REGC02', 'Y', ?, NOW(), ?, 'Y')", blogId, MEMBER, bbsId);
		jdbc.update("INSERT INTO COMTNBBSMASTER (BBS_ID, BBS_TY_CODE, BBS_NM, BBS_INTRCN, REPLY_POSBL_AT,"
				+ " FILE_ATCH_POSBL_AT, ATCH_POSBL_FILE_NUMBER, USE_AT, BLOG_ID, FRST_REGISTER_ID, FRST_REGIST_PNTTM)"
				+ " VALUES (?, 'BBST01', 'n', 'i', 'Y', 'N', 0, 'Y', ?, ?, NOW())", bbsId, blogId, MEMBER);
		EgovArticleDAO articleDAO = new EgovArticleDAO();
		articleDAO.setSqlSessionFactory(sqlSessionFactory);
		EgovArticleServiceImpl articles = new EgovArticleServiceImpl();
		ReflectionTestUtils.setField(articles, "egovArticleDao", articleDAO);
		BoardVO vo = new BoardVO();
		vo.setBbsId(bbsId);
		vo.setBlogId(blogId);
		vo.setNttId(1L);
		vo.setRecordCountPerPage(10);

		login(MEMBER, "GNR", "ROLE_USER");
		articles.assertBoardOpen(bbsId);
		assertEquals(1, articles.selectBlogNmList(vo).size());

		// 사용중지면 개설자 본인과 관리자도 블로그 메인과 글을 쓸 수 없다
		jdbc.update("UPDATE COMTNBLOG SET USE_AT = 'N' WHERE BLOG_ID = ?", blogId);
		new org.mybatis.spring.SqlSessionTemplate(sqlSessionFactory).clearCache();
		login(MEMBER, "USR", "ROLE_USER", "ROLE_ADMIN");
		for (org.junit.jupiter.api.function.Executable call : Arrays.<org.junit.jupiter.api.function.Executable>asList(
				() -> articles.assertBoardOpen(bbsId), () -> articles.selectBlogNmList(vo),
				() -> articles.selectArticleDetailDefault(vo), () -> articles.selectArticleDetailCn(vo),
				() -> articles.selectArticleDetailNoCount(vo), () -> articles.insertArticleAndFiles(vo, null),
				() -> articles.updateArticle(vo), () -> articles.deleteArticle(vo))) {
			assertThrows(egovframework.com.cmm.exception.EgovClosedBlogException.class, call);
		}
	}

	@Test
	void onlyBlogOwnerOrAdminChangesUseAt() {
		String blogId = "BLOG_KVEUSEAT000001";
		jdbc.update("INSERT INTO COMTNBLOG (BLOG_ID, BLOG_NM, BLOG_INTRCN, REGIST_SE_CODE, USE_AT, FRST_REGISTER_ID,"
				+ " FRST_REGIST_PNTTM, BLOG_AT) VALUES (?, 'n', 'i', 'REGC02', 'Y', ?, NOW(), 'Y')", blogId, MEMBER);
		egovframework.com.cop.bbs.service.impl.EgovBBSMasterDAO dao = new egovframework.com.cop.bbs.service.impl.EgovBBSMasterDAO();
		dao.setSqlSessionFactory(sqlSessionFactory);
		egovframework.com.cop.bbs.service.impl.EgovBBSMasterServiceImpl service = new egovframework.com.cop.bbs.service.impl.EgovBBSMasterServiceImpl();
		ReflectionTestUtils.setField(service, "egovBBSMasterDao", dao);
		egovframework.com.cop.bbs.web.EgovBBSMasterController blogs = egovframework.com.test.EgovTestValidators.noOp(new egovframework.com.cop.bbs.web.EgovBBSMasterController());
		ReflectionTestUtils.setField(blogs, "egovBBSMasterService", service);
		String sql = "SELECT USE_AT FROM COMTNBLOG WHERE BLOG_ID = ?";

		// 비로그인, 다른 회원, 관리자가 아닌 업무회원은 바꿀 수 없다
		Class<? extends Exception> denied = egovframework.com.cmm.exception.EgovAccessDeniedException.class;
		login(null, null);
		assertThrows(RuntimeException.class, () -> changeBlogUseAt(service, blogId, "N"));
		login(OTHER, "GNR", "ROLE_USER");
		assertThrows(denied, () -> changeBlogUseAt(service, blogId, "N"));
		login(OTHER, "USR", "ROLE_USER");
		assertThrows(denied, () -> changeBlogUseAt(service, blogId, "N"));
		assertEquals("Y", jdbc.queryForObject(sql, String.class, blogId));

		login(MEMBER, "GNR", "ROLE_USER");
		assertThrows(denied, () -> changeBlogUseAt(service, "BLOG_NOT_EXIST00000", "N"));
		assertThrows(RuntimeException.class, () -> changeBlogUseAt(service, blogId, "X"));
		assertEquals("Y", jdbc.queryForObject(sql, String.class, blogId));

		// 개설자는 중지하고 다시 열 수 있고, 같은 값을 두 번 보내도 오류가 나지 않는다
		for (String useAt : new String[] { "N", "N", "Y" }) {
			changeBlogUseAt(service, blogId, useAt);
			assertEquals(useAt, jdbc.queryForObject(sql, String.class, blogId));
		}

		// 관리자는 남의 블로그도 바꿀 수 있고, 지정한 블로그만 바뀐다. 바꾼 사람이 남는다
		String otherBlogId = "BLOG_KVEUSEAT000002";
		jdbc.update("INSERT INTO COMTNBLOG (BLOG_ID, BLOG_NM, BLOG_INTRCN, REGIST_SE_CODE, USE_AT, FRST_REGISTER_ID,"
				+ " FRST_REGIST_PNTTM, BLOG_AT) VALUES (?, 'n', 'i', 'REGC02', 'Y', ?, NOW(), 'Y')", otherBlogId, MEMBER);
		login(OTHER, "USR", "ROLE_USER", "ROLE_ADMIN");
		for (String useAt : new String[] { "N", "Y", "N" }) {
			changeBlogUseAt(service, blogId, useAt);
			assertEquals(useAt, jdbc.queryForObject(sql, String.class, blogId));
		}
		assertEquals("Y", jdbc.queryForObject(sql, String.class, otherBlogId));
		assertEquals(OTHER, jdbc.queryForObject("SELECT LAST_UPDUSR_ID FROM COMTNBLOG WHERE BLOG_ID = ?", String.class, blogId));
		assertThrows(denied, () -> changeBlogUseAt(service, "BLOG_NOT_EXIST00000", "N"));
		assertThrows(denied, () -> changeBlogUseAt(service, "", "N"));

		// 관리자가 중지한 블로그는 개설자가 열 수 없고, 중지를 다시 보내 변경자를 자기로 바꿀 수도 없다
		login(MEMBER, "GNR", "ROLE_USER");
		for (String useAt : new String[] { "Y", "N", "Y" }) {
			assertThrows(denied, () -> changeBlogUseAt(service, blogId, useAt));
		}
		assertEquals("N", jdbc.queryForObject(sql, String.class, blogId));
		assertEquals(OTHER, jdbc.queryForObject("SELECT LAST_UPDUSR_ID FROM COMTNBLOG WHERE BLOG_ID = ?", String.class, blogId));

		// 관리자가 다시 열면 개설자도 예전처럼 중지하고 열 수 있다
		login(OTHER, "USR", "ROLE_USER", "ROLE_ADMIN");
		changeBlogUseAt(service, blogId, "Y");
		login(MEMBER, "GNR", "ROLE_USER");
		for (String useAt : new String[] { "N", "Y" }) {
			changeBlogUseAt(service, blogId, useAt);
			assertEquals(useAt, jdbc.queryForObject(sql, String.class, blogId));
		}
	}

	/** 블로그 상세·수정 화면: 개설자는 이름·소개·사용여부, 관리자는 남의 블로그의 사용여부만 */
	@Test
	void blogEditScreenFollowsOwnerAndAdminRules() {
		String blogId = "BLOG_KVEEDIT0000001";
		String otherBlogId = "BLOG_KVEEDIT0000002";
		for (String each : new String[] { blogId, otherBlogId }) {
			jdbc.update("INSERT INTO COMTNBLOG (BLOG_ID, BLOG_NM, BLOG_INTRCN, REGIST_SE_CODE, USE_AT, FRST_REGISTER_ID,"
					+ " FRST_REGIST_PNTTM, BLOG_AT) VALUES (?, 'n', 'i', 'REGC02', 'Y', ?, NOW(), 'Y')", each, MEMBER);
		}
		egovframework.com.cop.bbs.service.impl.EgovBBSMasterDAO dao = new egovframework.com.cop.bbs.service.impl.EgovBBSMasterDAO();
		dao.setSqlSessionFactory(sqlSessionFactory);
		egovframework.com.cop.bbs.service.impl.EgovBBSMasterServiceImpl service = new egovframework.com.cop.bbs.service.impl.EgovBBSMasterServiceImpl();
		ReflectionTestUtils.setField(service, "egovBBSMasterDao", dao);
		egovframework.com.cop.bbs.web.EgovBBSMasterController blogs = egovframework.com.test.EgovTestValidators.noOp(new egovframework.com.cop.bbs.web.EgovBBSMasterController());
		ReflectionTestUtils.setField(blogs, "egovBBSMasterService", service);
		String row = "SELECT CONCAT(BLOG_NM, '/', BLOG_INTRCN, '/', USE_AT, '/', FRST_REGISTER_ID) FROM COMTNBLOG WHERE BLOG_ID = ?";
		Class<? extends Exception> denied = egovframework.com.cmm.exception.EgovAccessDeniedException.class;
		String blogList = "forward:/cop/bbs/selectBlogList.do";
		String form = "egovframework/com/cop/bbs/EgovBlogUpdt";
		egovframework.com.cop.bbs.service.BlogVO vo = new egovframework.com.cop.bbs.service.BlogVO();
		vo.setBlogId(blogId);
		vo.setBlogNm("changed");
		vo.setBlogIntrcn("intro2");
		vo.setUseAt("N");
		// 요청으로 보낸 개설자는 쓰이지 않아야 한다
		vo.setFrstRegisterId(OTHER);
		BindingResult ok = new BeanPropertyBindingResult(vo, "blogMasterVO");

		login(null, null);
		assertEquals(LOGIN_PAGE, blogs.selectBlogMasterDetail(blogId, new ExtendedModelMap()));
		assertEquals(LOGIN_PAGE, blogs.updateBlogMasterView(blogId, new ExtendedModelMap()));
		assertEquals(LOGIN_PAGE, blogs.updateBlogMaster(vo, ok, new ExtendedModelMap()));

		// 다른 회원과 관리자가 아닌 업무회원: 상세는 보지만 수정 버튼이 없고, 수정화면·저장은 거부된다
		for (String userSe : new String[] { "GNR", "USR" }) {
			login(OTHER, userSe, "ROLE_USER");
			ExtendedModelMap detail = new ExtendedModelMap();
			assertEquals("egovframework/com/cop/bbs/EgovBlogDetail", blogs.selectBlogMasterDetail(blogId, detail));
			assertEquals(Boolean.FALSE, detail.get("canEdit"));
			assertThrows(denied, () -> blogs.updateBlogMasterView(blogId, new ExtendedModelMap()));
			assertThrows(denied, () -> blogs.updateBlogMaster(vo, ok, new ExtendedModelMap()));
		}
		assertEquals("n/i/Y/" + MEMBER, jdbc.queryForObject(row, String.class, blogId));

		// 개설자: 없는 블로그·잘못된 사용여부·입력 오류는 저장되지 않는다
		login(MEMBER, "GNR", "ROLE_USER");
		assertThrows(denied, () -> blogs.selectBlogMasterDetail("BLOG_NOT_EXIST00000", new ExtendedModelMap()));
		assertThrows(denied, () -> blogs.selectBlogMasterDetail("", new ExtendedModelMap()));
		ExtendedModelMap ownerDetail = new ExtendedModelMap();
		blogs.selectBlogMasterDetail(blogId, ownerDetail);
		assertEquals(Boolean.TRUE, ownerDetail.get("canEdit"));
		assertEquals(Boolean.FALSE, ownerDetail.get("closedByAdmin"));
		ExtendedModelMap ownerForm = new ExtendedModelMap();
		assertEquals(form, blogs.updateBlogMasterView(blogId, ownerForm));
		assertEquals(Boolean.FALSE, ownerForm.get("useAtOnly"));
		assertEquals("i", ((egovframework.com.cop.bbs.service.BlogVO) ownerForm.get("blogMasterVO")).getBlogIntrcn());
		BindingResult invalid = new BeanPropertyBindingResult(vo, "blogMasterVO");
		invalid.reject("errors.required");
		assertEquals(form, blogs.updateBlogMaster(vo, invalid, new ExtendedModelMap()));
		vo.setUseAt("X");
		assertEquals(form, blogs.updateBlogMaster(vo, new BeanPropertyBindingResult(vo, "blogMasterVO"), new ExtendedModelMap()));
		vo.setUseAt("N");
		assertEquals("n/i/Y/" + MEMBER, jdbc.queryForObject(row, String.class, blogId));

		// 개설자는 이름·소개·사용여부를 바꾸고, 스스로 중지한 블로그는 다시 열 수 있다. 다른 블로그는 그대로다
		assertEquals(blogList, blogs.updateBlogMaster(vo, ok, new ExtendedModelMap()));
		assertEquals("changed/intro2/N/" + MEMBER, jdbc.queryForObject(row, String.class, blogId));
		assertEquals("n/i/Y/" + MEMBER, jdbc.queryForObject(row, String.class, otherBlogId));
		vo.setUseAt("Y");
		blogs.updateBlogMaster(vo, ok, new ExtendedModelMap());
		assertEquals("changed/intro2/Y/" + MEMBER, jdbc.queryForObject(row, String.class, blogId));

		// 관리자는 남의 블로그에서 사용여부만 바꾼다. 이름·소개는 보내도 바뀌지 않는다
		login(OTHER, "USR", "ROLE_USER", "ROLE_ADMIN");
		ExtendedModelMap adminForm = new ExtendedModelMap();
		assertEquals(form, blogs.updateBlogMasterView(blogId, adminForm));
		assertEquals(Boolean.TRUE, adminForm.get("useAtOnly"));
		vo.setBlogNm("hack");
		vo.setBlogIntrcn("hack");
		vo.setUseAt("N");
		assertEquals(blogList, blogs.updateBlogMaster(vo, ok, new ExtendedModelMap()));
		assertEquals("changed/intro2/N/" + MEMBER, jdbc.queryForObject(row, String.class, blogId));
		assertEquals("n/i/Y/" + MEMBER, jdbc.queryForObject(row, String.class, otherBlogId));

		// 관리자가 중지한 블로그는 개설자가 수정화면으로도 바꿀 수 없다
		login(MEMBER, "GNR", "ROLE_USER");
		ExtendedModelMap closedDetail = new ExtendedModelMap();
		blogs.selectBlogMasterDetail(blogId, closedDetail);
		assertEquals(Boolean.TRUE, closedDetail.get("closedByAdmin"));
		assertEquals(Boolean.FALSE, closedDetail.get("canEdit"));
		vo.setUseAt("Y");
		assertThrows(denied, () -> blogs.updateBlogMasterView(blogId, new ExtendedModelMap()));
		assertThrows(denied, () -> blogs.updateBlogMaster(vo, ok, new ExtendedModelMap()));
		assertEquals("changed/intro2/N/" + MEMBER, jdbc.queryForObject(row, String.class, blogId));

		// 관리자가 수정화면에서 다시 열면 개설자도 다시 수정할 수 있다
		login(OTHER, "USR", "ROLE_USER", "ROLE_ADMIN");
		blogs.updateBlogMaster(vo, ok, new ExtendedModelMap());
		login(MEMBER, "GNR", "ROLE_USER");
		vo.setBlogNm("mine");
		blogs.updateBlogMaster(vo, ok, new ExtendedModelMap());
		assertEquals("mine/hack/Y/" + MEMBER, jdbc.queryForObject(row, String.class, blogId));
	}

	/** 블로그·커뮤니티의 이름·소개는 필터가 바꾼 글자를 되돌려 입력한 그대로 저장한다 */
	@Test
	void nameAndIntroAreStoredAsTyped() {
		String filtered = "&lt;b&gt; &quot;a&quot; &apos;b&apos; &#40;c&#41;";
		String typed = "<b> \"a\" 'b' (c)";
		assertEquals(typed, egovframework.com.cmm.filter.HTMLTagFilterRequestWrapper.restore(filtered));
		assertEquals("a & b", egovframework.com.cmm.filter.HTMLTagFilterRequestWrapper.restore("a & b"));

		login(MEMBER, "GNR", "ROLE_USER");
		CommunityVO commu = new CommunityVO();
		commu.setCmmntyNm(filtered);
		commu.setCmmntyIntrcn(filtered);
		commu.setUseAt("Y");
		assertEquals(LIST, controller.insertCommuMaster(commu, commu, new BeanPropertyBindingResult(commu, "commuMasterVO"), new ExtendedModelMap()));
		String cmmntyId = jdbc.queryForObject("SELECT CMMNTY_ID FROM COMTNCMMNTY WHERE FRST_REGISTER_ID = ?", String.class, MEMBER);
		String commuRow = "SELECT CONCAT(CMMNTY_NM, '/', CMMNTY_INTRCN) FROM COMTNCMMNTY WHERE CMMNTY_ID = ?";
		assertEquals(typed + "/" + typed, jdbc.queryForObject(commuRow, String.class, cmmntyId));
		commu.setCmmntyId(cmmntyId);
		commu.setCmmntyNm("x&#40;1&#41;");
		commu.setCmmntyIntrcn(filtered);
		assertEquals(LIST, controller.updateCommuMaster(commu, commu, new BeanPropertyBindingResult(commu, "commuMasterVO"), new ExtendedModelMap()));
		assertEquals("x(1)/" + typed, jdbc.queryForObject(commuRow, String.class, cmmntyId));
		// 예전에 바뀐 채로 저장된 값도 수정화면 입력란에는 입력한 글자로 보인다
		jdbc.update("UPDATE COMTNCMMNTY SET CMMNTY_NM = 'old&#40;1&#41;' WHERE CMMNTY_ID = ?", cmmntyId);
		ExtendedModelMap commuForm = new ExtendedModelMap();
		controller.updateCommuMasterView(commu, commuForm);
		assertEquals("old(1)", ((CommunityVO) commuForm.get("commuMasterVO")).getCmmntyNm());

		String blogId = "BLOG_KVETYPED000001";
		jdbc.update("INSERT INTO COMTNBLOG (BLOG_ID, BLOG_NM, BLOG_INTRCN, REGIST_SE_CODE, USE_AT, FRST_REGISTER_ID,"
				+ " FRST_REGIST_PNTTM, BLOG_AT) VALUES (?, 'old&#40;1&#41;', 'i', 'REGC02', 'Y', ?, NOW(), 'Y')", blogId, MEMBER);
		egovframework.com.cop.bbs.service.impl.EgovBBSMasterDAO dao = new egovframework.com.cop.bbs.service.impl.EgovBBSMasterDAO();
		dao.setSqlSessionFactory(sqlSessionFactory);
		egovframework.com.cop.bbs.service.impl.EgovBBSMasterServiceImpl service = new egovframework.com.cop.bbs.service.impl.EgovBBSMasterServiceImpl();
		ReflectionTestUtils.setField(service, "egovBBSMasterDao", dao);
		egovframework.com.cop.bbs.web.EgovBBSMasterController blogs = egovframework.com.test.EgovTestValidators.noOp(new egovframework.com.cop.bbs.web.EgovBBSMasterController());
		ReflectionTestUtils.setField(blogs, "egovBBSMasterService", service);
		ExtendedModelMap blogForm = new ExtendedModelMap();
		blogs.updateBlogMasterView(blogId, blogForm);
		assertEquals("old(1)", ((egovframework.com.cop.bbs.service.BlogVO) blogForm.get("blogMasterVO")).getBlogNm());
		egovframework.com.cop.bbs.service.BlogVO blog = new egovframework.com.cop.bbs.service.BlogVO();
		blog.setBlogId(blogId);
		blog.setBlogNm(filtered);
		blog.setBlogIntrcn(filtered);
		blog.setUseAt("Y");
		blogs.updateBlogMaster(blog, new BeanPropertyBindingResult(blog, "blogMasterVO"), new ExtendedModelMap());
		assertEquals(typed + "/" + typed, jdbc.queryForObject("SELECT CONCAT(BLOG_NM, '/', BLOG_INTRCN) FROM COMTNBLOG WHERE BLOG_ID = ?", String.class, blogId));
	}

	/** 입력한 그대로 저장하므로, 이 값을 이스케이프 없이 출력하는 화면이 있으면 안 된다 */
	@Test
	void nameAndIntroAreNeverPrintedRaw() throws Exception {
		java.util.regex.Pattern raw = java.util.regex.Pattern.compile("\\$\\{[^}]*(blogNm|blogIntrcn|cmmntyNm|cmmntyIntrcn)[^}]*\\}");
		List<String> found = new java.util.ArrayList<>();
		try (java.util.stream.Stream<java.nio.file.Path> files = java.nio.file.Files.walk(java.nio.file.Paths.get("src/main/webapp/WEB-INF/jsp"))) {
			for (java.nio.file.Path file : (Iterable<java.nio.file.Path>) files.filter(f -> f.toString().endsWith(".jsp"))::iterator) {
				String text = new String(java.nio.file.Files.readAllBytes(file), java.nio.charset.StandardCharsets.UTF_8);
				// c:out 과 조건 검사(test=)에 쓰인 것을 지우고도 남으면 그대로 출력하는 곳이다
				String rest = text.replaceAll("<c:out\\s+value=(\"[^\"]*\"|'[^']*')[^>]*>", "").replaceAll("test=\"[^\"]*\"", "");
				if (raw.matcher(rest).find()) {
					found.add(file.toString());
				}
			}
		}
		assertEquals(Collections.<String>emptyList(), found);
	}

	@Test
	void adminClosesCommunityAndOwnerCannotReopen() {
		String id = "CMMNTY_KVEUSEAT00001";
		String otherId = "CMMNTY_KVEUSEAT00002";
		for (String each : new String[] { id, otherId }) {
			jdbc.update("INSERT INTO COMTNCMMNTY (CMMNTY_ID, CMMNTY_NM, CMMNTY_INTRCN, REGIST_SE_CODE, USE_AT, FRST_REGISTER_ID,"
					+ " FRST_REGIST_PNTTM) VALUES (?, 'n', 'i', 'REGC02', 'Y', ?, NOW())", each, MEMBER);
		}
		String sql = "SELECT USE_AT FROM COMTNCMMNTY WHERE CMMNTY_ID = ?";
		String updater = "SELECT LAST_UPDUSR_ID FROM COMTNCMMNTY WHERE CMMNTY_ID = ?";
		Class<? extends Exception> denied = egovframework.com.cmm.exception.EgovAccessDeniedException.class;
		CommunityVO vo = new CommunityVO();
		vo.setCmmntyId(id);
		vo.setCmmntyNm("changed");
		vo.setCmmntyIntrcn("changed");
		vo.setUseAt("Y");
		BindingResult ok = new BeanPropertyBindingResult(vo, "commuMasterVO");

		// 비로그인, 다른 회원, 관리자가 아닌 업무회원은 바꿀 수 없다
		login(null, null);
		assertThrows(RuntimeException.class, () -> changeCommuUseAt(id, "N"));
		login(OTHER, "GNR", "ROLE_USER");
		assertThrows(denied, () -> changeCommuUseAt(id, "N"));
		login(OTHER, "USR", "ROLE_USER");
		assertThrows(denied, () -> changeCommuUseAt(id, "N"));

		// 개설자가 스스로 중지한 것은 스스로 다시 열 수 있다
		login(MEMBER, "GNR", "ROLE_USER");
		assertThrows(RuntimeException.class, () -> changeCommuUseAt(id, "X"));
		for (String useAt : new String[] { "N", "N", "Y" }) {
			changeCommuUseAt(id, useAt);
			assertEquals(useAt, jdbc.queryForObject(sql, String.class, id));
		}

		// 관리자는 지정한 커뮤니티의 사용여부만 바꿀 수 있고, 이름·소개 수정과 삭제는 여전히 개설자만 한다
		login(OTHER, "USR", "ROLE_USER", "ROLE_ADMIN");
		changeCommuUseAt(id, "N");
		assertEquals("N", jdbc.queryForObject(sql, String.class, id));
		assertEquals("Y", jdbc.queryForObject(sql, String.class, otherId));
		assertThrows(denied, () -> changeCommuUseAt("CMMNTY_NOT_EXIST0000", "N"));
		// 관리자는 수정화면에서도 사용여부만 바꾼다. 이름·소개는 보내도 바뀌지 않는다
		String name = "SELECT CMMNTY_NM FROM COMTNCMMNTY WHERE CMMNTY_ID = ?";
		ExtendedModelMap adminForm = new ExtendedModelMap();
		controller.updateCommuMasterView(vo, adminForm);
		assertEquals(Boolean.TRUE, adminForm.get("useAtOnly"));
		assertEquals(LIST, controller.updateCommuMaster(vo, vo, ok, new ExtendedModelMap()));
		assertEquals("Y", jdbc.queryForObject(sql, String.class, id));
		assertEquals("n", jdbc.queryForObject(name, String.class, id));
		// 관리자가 아닌 다른 회원은 수정화면으로도 바꿀 수 없다
		vo.setUseAt("N");
		login(OTHER, "USR", "ROLE_USER");
		assertThrows(denied, () -> controller.updateCommuMasterView(vo, new ExtendedModelMap()));
		assertThrows(denied, () -> controller.updateCommuMaster(vo, vo, ok, new ExtendedModelMap()));
		assertEquals("Y", jdbc.queryForObject(sql, String.class, id));
		login(OTHER, "USR", "ROLE_USER", "ROLE_ADMIN");
		controller.updateCommuMaster(vo, vo, ok, new ExtendedModelMap());
		assertEquals("N", jdbc.queryForObject(sql, String.class, id));
		assertEquals("n", jdbc.queryForObject(name, String.class, id));
		assertEquals("Y", jdbc.queryForObject(sql, String.class, otherId));
		vo.setUseAt("Y");
		assertThrows(denied, () -> controller.deleteCommuMaster(vo, vo, ok, new ExtendedModelMap()));

		// 관리자가 중지한 커뮤니티는 개설자가 버튼·수정·삭제 어느 쪽으로도 바꿀 수 없다
		login(MEMBER, "GNR", "ROLE_USER");
		for (org.junit.jupiter.api.function.Executable call : Arrays.<org.junit.jupiter.api.function.Executable>asList(
				() -> changeCommuUseAt(id, "Y"), () -> changeCommuUseAt(id, "N"),
				() -> controller.updateCommuMasterView(vo, new ExtendedModelMap()),
				() -> controller.updateCommuMaster(vo, vo, ok, new ExtendedModelMap()),
				() -> controller.deleteCommuMaster(vo, vo, ok, new ExtendedModelMap()))) {
			assertThrows(denied, call);
		}
		assertEquals("N", jdbc.queryForObject(sql, String.class, id));
		assertEquals(OTHER, jdbc.queryForObject(updater, String.class, id));

		// 관리자가 다시 열면 개설자도 예전처럼 수정하고 중지할 수 있다
		login(OTHER, "USR", "ROLE_USER", "ROLE_ADMIN");
		changeCommuUseAt(id, "Y");
		login(MEMBER, "GNR", "ROLE_USER");
		assertEquals(LIST, controller.updateCommuMaster(vo, vo, ok, new ExtendedModelMap()));
		changeCommuUseAt(id, "N");
		assertEquals("N", jdbc.queryForObject(sql, String.class, id));
	}

	@Test
	void adminIsNotLimited() {
		login(MEMBER, "USR", "ROLE_USER", "ROLE_ADMIN");
		assertEquals(LIST, insert(new ExtendedModelMap(), false));
		assertEquals(LIST, insert(new ExtendedModelMap(), false));
		assertEquals(2, count(MEMBER));
	}
}
