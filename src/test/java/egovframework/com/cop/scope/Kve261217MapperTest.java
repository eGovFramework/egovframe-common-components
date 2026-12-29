package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Map;

import javax.sql.DataSource;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ContextConfiguration;
import org.springframework.test.util.ReflectionTestUtils;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.impl.EgovArticleDAO;
import egovframework.com.cop.bbs.service.impl.EgovArticleServiceImpl;
import egovframework.com.test.EgovTestAbstractDAO;

/**
 * KISA 보안취약점 조치(KVE-2026-3891) 회귀 테스트 - 실제 DB.
 *
 * <p>남의 비밀글이 목록·건수·공지·블로그 조회에 나오지 않고, 제목·본문·작성자 검색으로도 찾을 수 없는지 확인한다.</p>
 */
// OwnerScopedListMapperTest 와 같은 컨텍스트를 쓴다(DB 연결 수를 늘리지 않기 위해).
@ContextConfiguration(classes = { EgovTestAbstractDAO.class, OwnerScopedListMapperTest.class, })
public class Kve261217MapperTest extends EgovTestAbstractDAO {

	private static final String WRITER = "USRCNFRM_99999999999"; // webmaster
	private static final String OTHER = "USRCNFRM_00000000001"; // 일반회원 USER
	private static final String BOARD = "BBSMSTR_KVE389100001";

	@Autowired
	private EgovArticleDAO egovArticleDAO;
	@Autowired
	@Qualifier("egov.dataSource")
	private DataSource dataSource;

	private EgovArticleServiceImpl service;
	private EgovUserDetailsService savedUserDetailsService;

	@BeforeEach
	void setUp() {
		savedUserDetailsService = new EgovUserDetailsHelper().getEgovUserDetailsService();
		service = new EgovArticleServiceImpl();
		ReflectionTestUtils.setField(service, "egovArticleDao", egovArticleDAO);

		JdbcTemplate jdbc = new JdbcTemplate(dataSource);
		jdbc.update("INSERT INTO COMTNBBSMASTER (BBS_ID, BBS_NM, BBS_TY_CODE, FILE_ATCH_POSBL_AT, ATCH_POSBL_FILE_NUMBER,"
				+ " USE_AT, FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES (?, 'kve3891', 'BBST01', 'N', 0, 'Y', ?, NOW())",
				BOARD, WRITER);
		String article = "INSERT INTO COMTNBBS (NTT_ID, BBS_ID, NTT_NO, NTT_SJ, NTT_CN, USE_AT, SECRET_AT, NOTICE_AT,"
				+ " NTCE_BGNDE, NTCE_ENDDE, SORT_ORDR, NTCR_NM, FRST_REGISTER_ID, FRST_REGIST_PNTTM)"
				+ " VALUES (?, ?, ?, ?, ?, 'Y', ?, 'Y', '10000101', '99991231', ?, 'kve', ?, NOW())";
		jdbc.update(article, 990038911L, BOARD, 1, "open-title", "open-body", "N", 1, WRITER);
		jdbc.update(article, 990038912L, BOARD, 2, "hidden-title", "hidden-body", "Y", 2, WRITER);
		// SECRET_AT 이 비어 있는 예전 글은 공개글이다
		jdbc.update(article, 990038913L, BOARD, 3, "old-title", "old-body", null, 3, WRITER);
	}

	@AfterEach
	void restoreUser() {
		new EgovUserDetailsHelper().setEgovUserDetailsService(savedUserDetailsService);
	}

	private static void login(String uniqId, String... authorities) {
		LoginVO login = new LoginVO();
		login.setUniqId(uniqId);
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

	private static BoardVO search(String cnd, String wrd) {
		BoardVO vo = new BoardVO();
		vo.setBbsId(BOARD);
		vo.setSearchCnd(cnd);
		vo.setSearchWrd(wrd);
		vo.setFirstIndex(0);
		vo.setRecordCountPerPage(100);
		// 요청으로 작성자 ID 를 보내도 로그인 정보로 덮어써야 한다
		vo.setReaderUniqId(WRITER);
		return vo;
	}

	@SuppressWarnings("unchecked")
	private List<String> titles(String cnd, String wrd) {
		Map<String, Object> map = service.selectArticleList(search(cnd, wrd));
		List<String> titles = names((List<BoardVO>) map.get("resultList"));
		assertEquals(Integer.toString(titles.size()), map.get("resultCnt"), "건수로도 비밀글의 존재를 알 수 없어야 한다.");
		return titles;
	}

	private static List<String> names(List<BoardVO> rows) {
		List<String> titles = new ArrayList<>();
		for (BoardVO row : rows) {
			titles.add(row.getNttSj());
		}
		Collections.sort(titles);
		return titles;
	}

	private void assertSecretHidden() {
		List<String> visible = Arrays.asList("old-title", "open-title");
		assertEquals(visible, titles("", ""));
		assertEquals(Collections.emptyList(), titles("0", "hidden"), "제목 검색");
		assertEquals(Collections.emptyList(), titles("1", "hidden"), "본문 검색");
		assertEquals(Collections.singletonList("open-title"), titles("0", "open"));
		assertEquals(visible, names(service.selectNoticeArticleList(search("", ""))));
		assertEquals(visible, names(service.selectArticleDetailDefault(search("", ""))));
		assertEquals(2, service.selectArticleDetailDefaultCnt(search("", "")));
		assertEquals("N".equals(String.valueOf(service.selectArticleCnOne(search("", "")).getSecretAt())) ? "open-body"
				: "old-body", service.selectArticleCnOne(search("", "")).getNttCn());
	}

	@Test
	void otherUserCannotSeeSecretArticle() {
		login(OTHER, "ROLE_USER");
		assertSecretHidden();
	}

	@Test
	void anonymousCannotSeeSecretArticle() {
		login(null);
		assertSecretHidden();
	}

	@Test
	void adminFollowsTheSameRule() {
		login(OTHER, "ROLE_ADMIN");
		assertSecretHidden();
	}

	@Test
	void writerStillSeesOwnSecretArticle() {
		login(WRITER, "ROLE_USER");
		List<String> all = Arrays.asList("hidden-title", "old-title", "open-title");
		assertEquals(all, titles("", ""));
		assertEquals(Collections.singletonList("hidden-title"), titles("0", "hidden"));
		assertEquals(Collections.singletonList("hidden-title"), titles("1", "hidden-body"));
		assertEquals(all, names(service.selectNoticeArticleList(search("", ""))));
		assertEquals(all, names(service.selectArticleDetailDefault(search("", ""))));
		assertEquals(3, service.selectArticleDetailDefaultCnt(search("", "")));
	}

	@Test
	void boardWithOnlySecretArticleReturnsNothing() {
		new JdbcTemplate(dataSource).update("UPDATE COMTNBBS SET SECRET_AT = 'Y' WHERE BBS_ID = ?", BOARD);
		login(OTHER, "ROLE_USER");
		assertNull(service.selectArticleCnOne(search("", "")));
	}
}
