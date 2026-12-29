package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;

import javax.sql.DataSource;

import org.egovframe.rte.psl.dataaccess.util.EgovMap;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.context.annotation.ComponentScan;
import org.springframework.context.annotation.ComponentScan.Filter;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.FilterType;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ContextConfiguration;

import egovframework.com.cmm.ComDefaultVO;
import egovframework.com.cmm.ComOwnerScopeVO;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.impl.EgovArticleDAO;
import egovframework.com.cop.sms.service.SmsVO;
import egovframework.com.cop.sms.service.impl.SmsDAO;
import egovframework.com.cop.adb.service.impl.AddressBookDAO;
import egovframework.com.cop.smt.dsm.service.impl.DiaryManageDao;
import egovframework.com.cop.smt.sdm.service.impl.DeptSchdulManageDao;
import egovframework.com.uss.ion.ctn.service.impl.CtsnnManageDAO;
import egovframework.com.uss.ion.rwd.service.impl.RwardManageDAO;
import egovframework.com.uss.olp.qrm.service.impl.QustnrRespondManageDao;
import egovframework.com.cop.smt.sam.service.impl.AllSchdulManageDao;
import egovframework.com.test.EgovTestAbstractDAO;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639 유사) 회귀 테스트.
 *
 * <p>상세 조회가 작성자 본인 또는 관리자로 제한된 기능의 목록·건수 SQL 이 같은 경계를 따르는지 실제 DB 로 확인한다.
 * 다른 사람의 행은 목록에 나오지 않고, 목록에 보이지 않는 본문 검색으로도 걸리지 않아야 한다.</p>
 */
@ContextConfiguration(classes = { EgovTestAbstractDAO.class, OwnerScopedListMapperTest.class, })
@Configuration
@ComponentScan(useDefaultFilters = false, basePackages = { "egovframework.com.cop.sms.service.impl",
		"egovframework.com.cop.smt.dsm.service.impl", "egovframework.com.cop.smt.sam.service.impl",
		"egovframework.com.cop.bbs.service.impl", "egovframework.com.cop.smt.sdm.service.impl",
		"egovframework.com.uss.ion.ctn.service.impl", "egovframework.com.uss.ion.rwd.service.impl",
		"egovframework.com.uss.olp.qrm.service.impl", "egovframework.com.cop.adb.service.impl",
		"egovframework.com.cop.com.service.impl", }, includeFilters = {
				@Filter(type = FilterType.ASSIGNABLE_TYPE, classes = { SmsDAO.class, DiaryManageDao.class,
						AllSchdulManageDao.class, EgovArticleDAO.class,
						// OwnListScopeMapperTest 가 같은 컨텍스트를 함께 쓴다(DB 연결 수를 늘리지 않기 위해)
						DeptSchdulManageDao.class, CtsnnManageDAO.class, RwardManageDAO.class,
						QustnrRespondManageDao.class, AddressBookDAO.class,
						// Kve261214MapperTest 도 같은 컨텍스트를 쓴다
						egovframework.com.cop.com.service.impl.EgovUserInfManageDAO.class, }) })
public class OwnerScopedListMapperTest extends EgovTestAbstractDAO {

	private static final String OWNER = "USRCNFRM_OWNER000001";
	private static final String OTHER = "USRCNFRM_OTHER000001";
	private static final String SECRET = "zqxsecretbody";

	@Autowired
	private SmsDAO smsDAO;
	@Autowired
	private DiaryManageDao diaryManageDao;
	@Autowired
	private AllSchdulManageDao allSchdulManageDao;
	@Autowired
	private EgovArticleDAO egovArticleDAO;
	@Autowired
	@Qualifier("egov.dataSource")
	private DataSource dataSource;

	private JdbcTemplate jdbc;

	@BeforeEach
	void insertOwnersRows() {
		jdbc = new JdbcTemplate(dataSource);
		jdbc.update("INSERT INTO COMTNSMS (SMS_ID, TRNSMIS_TELNO, TRNSMIS_CN, FRST_REGISTER_ID, FRST_REGIST_PNTTM)"
				+ " VALUES ('SMSID_TEST0000000001', '0101111', ?, ?, NOW())", SECRET, OWNER);
		// 개인일정(2) 과 부서일정(1)
		jdbc.update("INSERT INTO COMTNSCHDULINFO (SCHDUL_ID, SCHDUL_KND_CODE, SCHDUL_NM, SCHDUL_CN, SCHDUL_CHARGER_ID,"
				+ " FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES ('SCHDUL_TEST000000001', '2', 'private', ?, ?, ?, NOW())",
				SECRET, OWNER, OWNER);
		jdbc.update("INSERT INTO COMTNSCHDULINFO (SCHDUL_ID, SCHDUL_KND_CODE, SCHDUL_NM, SCHDUL_CN, SCHDUL_CHARGER_ID,"
				+ " FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES ('SCHDUL_TEST000000002', '1', 'dept', ?, ?, ?, NOW())",
				SECRET, OWNER, OWNER);
		jdbc.update("INSERT INTO COMTNDIARYINFO (SCHDUL_ID, DIARY_ID, DIARY_NM, DRCT_MATTER, PARTCLR_MATTER,"
				+ " FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES ('SCHDUL_TEST000000001', 'DIARY_TEST0000000001',"
				+ " 'diary', ?, ?, ?, NOW())", SECRET, SECRET, OWNER);
	}

	private ComOwnerScopeVO scope(String uniqId, boolean admin, String condition) {
		ComDefaultVO searchVO = new ComDefaultVO();
		searchVO.setFirstIndex(0);
		searchVO.setRecordCountPerPage(1000);
		searchVO.setSearchCondition(condition);
		searchVO.setSearchKeyword(SECRET);
		return ComOwnerScopeVO.of(searchVO, uniqId, admin);
	}

	private boolean has(List<EgovMap> rows, String key, String value) {
		for (EgovMap row : rows) {
			if (value.equals(String.valueOf(row.get(key)).trim())) {
				return true;
			}
		}
		return false;
	}

	// ------------------------------------------------------------ 문자메시지

	private SmsVO smsSearch(String uniqId, String adminAt) {
		SmsVO smsVO = new SmsVO();
		smsVO.setFirstIndex(0);
		smsVO.setRecordCountPerPage(1000);
		smsVO.setSearchCnd("1"); // 전송내용 검색
		smsVO.setSearchWrd(SECRET);
		smsVO.setUniqId(uniqId);
		if (adminAt != null) {
			smsVO.setAdminAt(adminAt);
		}
		return smsVO;
	}

	@Test
	void smsListIsScopedToSender() {
		assertEquals(0, smsDAO.selectSmsInfs(smsSearch(OTHER, "N")).size(), "다른 사람의 문자는 본문 검색에 걸리면 안 된다.");
		assertEquals(0, smsDAO.selectSmsInfsCnt(smsSearch(OTHER, "N")));
		assertEquals(0, smsDAO.selectSmsInfsCnt(smsSearch("", null)), "조회 범위가 없으면 조회되지 않아야 한다.");

		assertEquals(1, smsDAO.selectSmsInfs(smsSearch(OWNER, "N")).size());
		assertEquals(1, smsDAO.selectSmsInfsCnt(smsSearch(OWNER, "N")));
		assertEquals(1, smsDAO.selectSmsInfsCnt(smsSearch(OTHER, "Y")), "관리자는 조회된다.");
	}

	// ------------------------------------------------------------ 일지

	@Test
	void diaryListIsScopedToWriter() {
		for (String condition : new String[] { "DRCT_MATTER", "PARTCLR_MATTER" }) {
			assertEquals(0, diaryManageDao.selectDiaryManageList(scope(OTHER, false, condition)).size(), condition);
			assertEquals(0, diaryManageDao.selectDiaryManageListCnt(scope(OTHER, false, condition)), condition);
			assertEquals(1, diaryManageDao.selectDiaryManageList(scope(OWNER, false, condition)).size(), condition);
			assertEquals(1, diaryManageDao.selectDiaryManageListCnt(scope(OWNER, false, condition)), condition);
			assertEquals(1, diaryManageDao.selectDiaryManageListCnt(scope(OTHER, true, condition)), condition);
		}
		assertEquals(0, diaryManageDao.selectDiaryManageListCnt(scope("", false, "DRCT_MATTER")));
	}

	// ------------------------------------------------------------ 전체일정

	@Test
	void allScheduleListHidesOthersPrivateSchedule() {
		List<EgovMap> forOther = allSchdulManageDao.selectAllSchdulManageeList(scope(OTHER, false, "SCHDUL_CN"));
		assertFalse(has(forOther, "schdulId", "SCHDUL_TEST000000001"), "다른 사람의 개인일정은 본문 검색에 걸리면 안 된다.");
		// KVE-2026-3620 조치 - 다른 부서의 부서일정도 나오지 않는다(부서일정 목록과 같은 기준)
		assertFalse(has(forOther, "schdulId", "SCHDUL_TEST000000002"), "다른 부서의 부서일정은 조회되면 안 된다.");
		assertEquals(0, allSchdulManageDao.selectAllSchdulManageListCnt(scope(OTHER, false, "SCHDUL_CN")));

		jdbc.update("UPDATE COMTNSCHDULINFO SET SCHDUL_DEPT_ID = 'ORGNZT_TESTDEPT00009' WHERE SCHDUL_ID LIKE 'SCHDUL_TEST00000000_'");
		ComOwnerScopeVO sameDept = ComOwnerScopeVO.of(scope(OTHER, false, "SCHDUL_CN"), OTHER, "ORGNZT_TESTDEPT00009", false);
		List<EgovMap> forSameDept = allSchdulManageDao.selectAllSchdulManageeList(sameDept);
		assertTrue(has(forSameDept, "schdulId", "SCHDUL_TEST000000002"), "본인 부서의 부서일정은 조회된다.");
		assertFalse(has(forSameDept, "schdulId", "SCHDUL_TEST000000001"), "같은 부서라도 남의 개인일정은 조회되면 안 된다.");
		assertEquals(1, allSchdulManageDao.selectAllSchdulManageListCnt(sameDept));
		ComOwnerScopeVO noDept = ComOwnerScopeVO.of(scope(OTHER, false, "SCHDUL_CN"), OTHER, " ", false);
		assertEquals(0, allSchdulManageDao.selectAllSchdulManageListCnt(noDept), "부서가 없는 사용자에게 부서일정이 나오면 안 된다.");

		List<EgovMap> forOwner = allSchdulManageDao.selectAllSchdulManageeList(scope(OWNER, false, "SCHDUL_CN"));
		assertTrue(has(forOwner, "schdulId", "SCHDUL_TEST000000001"));
		assertEquals(2, allSchdulManageDao.selectAllSchdulManageListCnt(scope(OWNER, false, "SCHDUL_CN")));
		assertEquals(2, allSchdulManageDao.selectAllSchdulManageListCnt(scope(OTHER, true, "SCHDUL_CN")));
	}

	// ------------------------------------------------------------ 게시판 비밀글

	private BoardVO articleSearch(String bbsId, String cnd, String wrd, String readerUniqId) {
		BoardVO boardVO = new BoardVO();
		boardVO.setBbsId(bbsId);
		boardVO.setFirstIndex(0);
		boardVO.setRecordCountPerPage(1000);
		boardVO.setSearchCnd(cnd);
		boardVO.setSearchWrd(wrd);
		boardVO.setReaderUniqId(readerUniqId);
		return boardVO;
	}

	@Test
	void secretArticleIsNotFoundByBodySearchOfOthers() {
		String bbsId = "BBSMSTR_TEST00000001";
		jdbc.update("INSERT INTO COMTNBBSMASTER (BBS_ID, BBS_NM, BBS_TY_CODE, FILE_ATCH_POSBL_AT, ATCH_POSBL_FILE_NUMBER,"
				+ " USE_AT, FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES (?, 'scope test', 'BBST01', 'N', 0, 'Y', ?, NOW())",
				bbsId, OWNER);
		String insert = "INSERT INTO COMTNBBS (NTT_ID, BBS_ID, NTT_NO, NTT_SJ, NTT_CN, USE_AT, SECRET_AT, SORT_ORDR,"
				+ " FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES (?, ?, ?, ?, ?, 'Y', ?, ?, ?, NOW())";
		jdbc.update(insert, 990000001L, bbsId, 1, "secret title", SECRET, "Y", 1, OWNER);
		jdbc.update(insert, 990000002L, bbsId, 2, "open title", SECRET, "N", 2, OWNER);

		// 본문 검색: 남의 비밀글은 빠지고 공개글만 나온다
		List<BoardVO> forOther = egovArticleDAO.selectArticleList(articleSearch(bbsId, "1", SECRET, OTHER));
		assertEquals(1, forOther.size());
		assertEquals("open title", forOther.get(0).getNttSj());
		assertEquals(1, egovArticleDAO.selectArticleListCnt(articleSearch(bbsId, "1", SECRET, OTHER)));
		assertEquals(1, egovArticleDAO.selectArticleListCnt(articleSearch(bbsId, "1", SECRET, "")));

		// 작성자 본인은 자기 비밀글도 검색된다
		assertEquals(2, egovArticleDAO.selectArticleListCnt(articleSearch(bbsId, "1", SECRET, OWNER)));

		// 검색하지 않은 목록·제목 검색에도 남의 비밀글은 나오지 않는다(KVE-2026-3891)
		assertEquals(1, egovArticleDAO.selectArticleListCnt(articleSearch(bbsId, "", "", OTHER)));
		assertEquals(0, egovArticleDAO.selectArticleListCnt(articleSearch(bbsId, "0", "secret title", OTHER)));
	}
}
