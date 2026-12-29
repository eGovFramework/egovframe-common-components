package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.InputStream;
import java.util.List;
import java.util.Map;
import java.util.Properties;

import javax.sql.DataSource;
import javax.xml.parsers.DocumentBuilderFactory;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.core.io.ClassPathResource;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ContextConfiguration;
import org.w3c.dom.Element;
import org.w3c.dom.NodeList;

import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.impl.EgovArticleDAO;
import egovframework.com.cop.com.service.UserInfVO;
import egovframework.com.cop.com.service.impl.EgovUserInfManageDAO;
import egovframework.com.test.EgovTestAbstractDAO;

/**
 * KISA 보안취약점 조치(KVE-2026-3619, 3649, 3650) 회귀 테스트 - 실제 DB.
 *
 * <p>사용자 목록의 조회 범위, 방명록 목록의 게시판 유형·비밀글 조건, 로그인·권한 조회 SQL 의 중복 아이디 처리를 확인한다.</p>
 */
// OwnerScopedListMapperTest 와 같은 컨텍스트를 쓴다(DB 연결 수를 늘리지 않기 위해).
@ContextConfiguration(classes = { EgovTestAbstractDAO.class, OwnerScopedListMapperTest.class, })
public class Kve261214MapperTest extends EgovTestAbstractDAO {

	// 초기 데이터에 있는 사용자
	private static final String EMP = "USRCNFRM_00000000000"; // 업무사용자 TEST1 (ROLE_ADMIN)
	private static final String EMP_DEPT = "ORGNZT_0000000000000";
	private static final String SAME_DEPT_EMP = "USRCNFRM_99999999999"; // 업무사용자 webmaster, 같은 부서
	private static final String GNR = "USRCNFRM_00000000001"; // 일반회원 USER

	@Autowired
	private EgovUserInfManageDAO egovUserInfManageDAO;
	@Autowired
	private EgovArticleDAO egovArticleDAO;
	@Autowired
	@Qualifier("egov.dataSource")
	private DataSource dataSource;

	private JdbcTemplate jdbc;

	@BeforeEach
	void setUp() {
		jdbc = new JdbcTemplate(dataSource);
	}

	// ------------------------------------------------------------ KVE-2026-3619 사용자 목록

	private UserInfVO userSearch(String adminAt, String uniqId, String orgnztId) {
		UserInfVO vo = new UserInfVO();
		vo.setSearchCnd("0");
		vo.setSearchWrd("");
		vo.setFirstIndex(0);
		vo.setRecordCountPerPage(100000);
		if (adminAt != null) {
			vo.setAdminAt(adminAt);
			vo.setScopeUniqId(uniqId);
			vo.setScopeOrgnztId(orgnztId);
		}
		return vo;
	}

	private boolean hasUser(List<UserInfVO> rows, String uniqId) {
		for (UserInfVO row : rows) {
			if (uniqId.equals(row.getUniqId())) {
				return true;
			}
		}
		return false;
	}

	@Test
	void userListIsScopedToSelfAndOwnDept() {
		// 일반회원(부서 없음): 본인만
		List<UserInfVO> forMember = egovUserInfManageDAO.selectUserList(userSearch("N", GNR, null));
		assertEquals(1, forMember.size(), "부서가 없는 일반회원에게는 본인만 조회돼야 한다.");
		assertTrue(hasUser(forMember, GNR));
		assertEquals(1, egovUserInfManageDAO.selectUserListCnt(userSearch("N", GNR, null)));

		// 업무사용자: 본인과 같은 부서 직원, 일반회원은 나오지 않는다
		List<UserInfVO> forEmp = egovUserInfManageDAO.selectUserList(userSearch("N", EMP, EMP_DEPT));
		assertTrue(hasUser(forEmp, EMP));
		assertTrue(hasUser(forEmp, SAME_DEPT_EMP), "같은 부서 직원은 조회된다.");
		assertFalse(hasUser(forEmp, GNR), "다른 사람(부서 밖)은 조회되면 안 된다.");
		assertEquals(forEmp.size(), egovUserInfManageDAO.selectUserListCnt(userSearch("N", EMP, EMP_DEPT)));

		// 조회 범위가 없으면(기본값) 아무 것도 조회되지 않는다
		assertEquals(0, egovUserInfManageDAO.selectUserList(userSearch(null, null, null)).size());
		assertEquals(0, egovUserInfManageDAO.selectUserListCnt(userSearch("N", "", null)));

		// 관리자는 전체
		List<UserInfVO> forAdmin = egovUserInfManageDAO.selectUserList(userSearch("Y", EMP, EMP_DEPT));
		assertTrue(hasUser(forAdmin, EMP) && hasUser(forAdmin, SAME_DEPT_EMP) && hasUser(forAdmin, GNR));
		assertEquals(forAdmin.size(), egovUserInfManageDAO.selectUserListCnt(userSearch("Y", EMP, EMP_DEPT)));
	}

	// ------------------------------------------------------------ KVE-2026-3650 방명록 목록

	private BoardVO guestSearch(String bbsId, String readerUniqId) {
		BoardVO vo = new BoardVO();
		vo.setBbsId(bbsId);
		vo.setFirstIndex(0);
		vo.setRecordCountPerPage(1000);
		vo.setReaderUniqId(readerUniqId);
		return vo;
	}

	private void board(String bbsId, String typeCode) {
		jdbc.update("INSERT INTO COMTNBBSMASTER (BBS_ID, BBS_NM, BBS_TY_CODE, FILE_ATCH_POSBL_AT, ATCH_POSBL_FILE_NUMBER,"
				+ " USE_AT, FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES (?, 'kve3650', ?, 'N', 0, 'Y', ?, NOW())", bbsId,
				typeCode, EMP);
	}

	private void article(long nttId, String bbsId, String title, String secretAt, String writer) {
		jdbc.update("INSERT INTO COMTNBBS (NTT_ID, BBS_ID, NTT_NO, NTT_SJ, NTT_CN, USE_AT, SECRET_AT, SORT_ORDR,"
				+ " FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES (?, ?, ?, ?, 'R3-SECRET-BODY', 'Y', ?, ?, ?, NOW())", nttId,
				bbsId, nttId % 1000, title, secretAt, nttId % 1000, writer);
	}

	@Test
	void guestListDoesNotReturnArticlesOfNormalBoard() {
		String normalBoard = "BBSMSTR_KVE365000001";
		String guestBoard = "BBSMSTR_KVE365000002";
		board(normalBoard, "BBST01");
		board(guestBoard, "BBST03");
		// 피해자(업무사용자 TEST1)가 일반 게시판에 쓴 비밀글과 공개글
		article(990003651L, normalBoard, "secret", "Y", EMP);
		article(990003652L, normalBoard, "open", "N", EMP);
		// 방명록 글
		article(990003653L, guestBoard, "guest", "N", EMP);
		article(990003654L, guestBoard, "guest secret", "Y", EMP);

		// 신고서의 공격: 방명록 목록에 일반 게시판 ID 를 넣는다
		assertEquals(0, egovArticleDAO.selectGuestArticleList(guestSearch(normalBoard, GNR)).size(),
				"일반 게시판의 글(비밀글 본문 포함)이 방명록 목록으로 나오면 안 된다.");
		assertEquals(0, egovArticleDAO.selectGuestArticleListCnt(guestSearch(normalBoard, GNR)));
		// 작성자 본인이 넣어도 방명록 목록으로는 나오지 않는다
		assertEquals(0, egovArticleDAO.selectGuestArticleList(guestSearch(normalBoard, EMP)).size());

		// 방명록 게시판은 종전대로, 단 비밀글은 작성자 본인에게만
		List<BoardVO> forOther = egovArticleDAO.selectGuestArticleList(guestSearch(guestBoard, GNR));
		assertEquals(1, forOther.size());
		assertEquals("guest", forOther.get(0).getNttSj());
		assertEquals(1, egovArticleDAO.selectGuestArticleListCnt(guestSearch(guestBoard, GNR)));
		assertEquals(2, egovArticleDAO.selectGuestArticleList(guestSearch(guestBoard, EMP)).size());
		assertEquals(2, egovArticleDAO.selectGuestArticleListCnt(guestSearch(guestBoard, EMP)));
	}

	// ------------------------------------------------------------ KVE-2026-3649 로그인·권한 조회 SQL

	/** 설정에 적힌 쿼리를 그대로 읽는다. 5.1 은 properties, 4.3 은 context-security.xml 이다. */
	private String securityQuery(String name) throws Exception {
		ClassPathResource props = new ClassPathResource("egovframework/egovProps/conf/egov-security-config.properties");
		if (props.exists()) {
			Properties properties = new Properties();
			try (InputStream in = props.getInputStream()) {
				properties.load(in);
			}
			return properties.getProperty(name);
		}
		DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
		factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);
		factory.setNamespaceAware(true);
		try (InputStream in = new ClassPathResource("egovframework/spring/com/context-security.xml").getInputStream()) {
			NodeList nodes = factory.newDocumentBuilder().parse(in).getElementsByTagNameNS("*", "config");
			for (int i = 0; i < nodes.getLength(); i++) {
				Element element = (Element) nodes.item(i);
				if (element.hasAttribute(name)) {
					return element.getAttribute(name);
				}
			}
		}
		return null;
	}

	private void member(String id, String esntlId) {
		jdbc.update("INSERT INTO COMTNGNRLMBER (MBER_ID, PASSWORD, MBER_NM, MBER_STTUS, ESNTL_ID, AREA_NO, MIDDLE_TELNO,"
				+ " END_TELNO, MBTLNUM, ZIP, ADRES, PASSWORD_HINT, PASSWORD_CNSR)"
				+ " VALUES (?, 'x', 'attacker', 'P', ?, '02', '1', '1', '010', '1', 'a', 'P01', 'a')", id, esntlId);
	}

	@Test
	void duplicatedIdDoesNotInheritAuthoritiesOfAnotherAccount() throws Exception {
		String usersQuery = securityQuery("jdbcUsersByUsernameQuery");
		String authoritiesQuery = securityQuery("jdbcAuthoritiesByUsernameQuery");
		assertNotNull(usersQuery);
		assertNotNull(authoritiesQuery);

		// 조치 전에 이미 만들어진 중복 아이디를 가정한다: 관리자(업무사용자 TEST1)와 같은 아이디의 일반회원
		String attacker = "USRCNFRM_KVE36490001";
		member("TEST1", attacker);
		// 초기 관리자 webmaster 는 ESNTL_ID 가 가장 크다. ESNTL_ID 가 더 작은 일반회원이 같은 아이디를 써도 밀려나면 안 된다
		member("webmaster", "USRCNFRM_KVE36490002");

		// 신고서의 공격: 일반회원 TEST1 로 로그인 → 시큐리티 사용자 조회에서 걸러진다
		assertEquals(0, jdbc.queryForList(usersQuery, "GNRTEST1").size(), "겹친 아이디의 일반회원은 로그인 대상이 아니어야 한다.");
		assertEquals(0, jdbc.queryForList(usersQuery, "GNRwebmaster").size());

		// 원래 관리자는 그대로 로그인되고 권한도 자기 것만 조회된다
		List<Map<String, Object>> admin = jdbc.queryForList(usersQuery, "USRTEST1");
		assertEquals(1, admin.size());
		assertEquals(EMP, admin.get(0).get("ESNTL_ID"));
		assertEquals(1, jdbc.queryForList(usersQuery, "USRwebmaster").size());

		// 공격자 계정에 따로 권한을 줘도 관리자 아이디의 권한 조회에 섞이지 않고, 관리자 권한이 공격자 쪽으로 가지도 않는다
		jdbc.update("INSERT INTO COMTNEMPLYRSCRTYESTBS (SCRTY_DTRMN_TRGET_ID, MBER_TY_CODE, AUTHOR_CODE)"
				+ " VALUES (?, 'USR01', 'ROLE_USER')", attacker);
		List<Map<String, Object>> authorities = jdbc.queryForList(authoritiesQuery, "TEST1");
		assertFalse(authorities.isEmpty());
		for (Map<String, Object> row : authorities) {
			assertEquals(EMP, row.get("USER_ID"), "권한은 로그인 대상 계정 하나의 것만 조회돼야 한다.");
		}

		// 겹치지 않는 아이디는 종전대로다
		assertEquals(1, jdbc.queryForList(usersQuery, "GNRUSER").size());
		assertEquals(1, jdbc.queryForList(authoritiesQuery, "USER").size());
	}
}
