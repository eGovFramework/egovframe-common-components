package egovframework.com.cop.scope;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

import javax.sql.DataSource;

import org.egovframe.rte.psl.dataaccess.util.EgovMap;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ContextConfiguration;

import egovframework.com.cmm.ComDefaultVO;
import egovframework.com.cmm.ComOwnerScopeVO;
import egovframework.com.cop.adb.service.AddressBookUserVO;
import egovframework.com.cop.adb.service.impl.AddressBookDAO;
import egovframework.com.cop.smt.sdm.service.impl.DeptSchdulManageDao;
import egovframework.com.test.EgovTestAbstractDAO;
import egovframework.com.uss.ion.ctn.service.CtsnnManageVO;
import egovframework.com.uss.ion.ctn.service.impl.CtsnnManageDAO;
import egovframework.com.uss.ion.rwd.service.RwardManageVO;
import egovframework.com.uss.ion.rwd.service.impl.RwardManageDAO;
import egovframework.com.uss.olp.qrm.service.impl.QustnrRespondManageDao;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639 유사) 회귀 테스트 2.
 *
 * <p>부서일정·경조·포상·설문 응답자·주소록 구성원 목록이 로그인 사용자 본인의 범위만 돌려주는지 실제 DB 로 확인한다.</p>
 */
// OwnerScopedListMapperTest 와 같은 컨텍스트를 쓴다. DAO 는 그 클래스의 @ComponentScan 에 등록돼 있다.
@ContextConfiguration(classes = { EgovTestAbstractDAO.class, OwnerScopedListMapperTest.class, })
public class OwnListScopeMapperTest extends EgovTestAbstractDAO {

	// 초기 데이터에 있는 사용자
	private static final String EMP = "USRCNFRM_00000000000"; // 업무사용자 TEST1
	private static final String EMP_DEPT = "ORGNZT_0000000000000";
	private static final String SAME_DEPT_EMP = "USRCNFRM_99999999999"; // 업무사용자 webmaster, 같은 부서
	private static final String GNR = "USRCNFRM_00000000001"; // 일반회원 USER
	private static final String STRANGER = "USRCNFRM_STRANGER001";
	private static final String MARK = "zqxownscope";

	@Autowired
	private DeptSchdulManageDao deptSchdulManageDao;
	@Autowired
	private CtsnnManageDAO ctsnnManageDAO;
	@Autowired
	private RwardManageDAO rwardManageDAO;
	@Autowired
	private QustnrRespondManageDao qustnrRespondManageDao;
	@Autowired
	private AddressBookDAO addressBookDAO;
	@Autowired
	@Qualifier("egov.dataSource")
	private DataSource dataSource;

	private JdbcTemplate jdbc;

	@BeforeEach
	void setUp() {
		jdbc = new JdbcTemplate(dataSource);
	}

	// ------------------------------------------------------------ 부서일정 일·주·월 목록

	private Map<String, String> monthSearch(String adminAt, String uniqId, String orgnztId) {
		Map<String, String> map = new HashMap<>();
		map.put("searchMode", "MONTH");
		map.put("searchMonth", "209901");
		if (adminAt != null) {
			map.put("adminAt", adminAt);
			map.put("uniqId", uniqId);
			map.put("orgnztId", orgnztId);
		}
		return map;
	}

	@Test
	void deptScheduleListIsScopedToOwnDeptOrOwnSchedule() {
		jdbc.update("INSERT INTO COMTNSCHDULINFO (SCHDUL_ID, SCHDUL_KND_CODE, SCHDUL_DEPT_ID, SCHDUL_NM, SCHDUL_CN,"
				+ " SCHDUL_BGNDE, SCHDUL_ENDDE, SCHDUL_CHARGER_ID, FRST_REGISTER_ID, FRST_REGIST_PNTTM)"
				+ " VALUES ('SCHDUL_TEST000000011', '1', 'ORGNZT_TESTDEPT00001', 'dept', ?, '20990110090000',"
				+ " '20990110100000', 'USRCNFRM_CHARGER0001', 'USRCNFRM_WRITER00001', NOW())", MARK);

		assertEquals(0, deptSchdulManageDao.selectDeptSchdulManageRetrieve(monthSearch("N", STRANGER, EMP_DEPT)).size(),
				"다른 부서의 일정은 조회되면 안 된다.");
		assertEquals(0, deptSchdulManageDao.selectDeptSchdulManageRetrieve(monthSearch("N", STRANGER, null)).size(),
				"부서 정보가 없는 사용자에게 조회되면 안 된다.");
		assertEquals(0, deptSchdulManageDao.selectDeptSchdulManageRetrieve(monthSearch(null, null, null)).size(),
				"조회 범위가 없으면 조회되지 않아야 한다.");

		assertEquals(1, deptSchdulManageDao.selectDeptSchdulManageRetrieve(monthSearch("N", STRANGER, "ORGNZT_TESTDEPT00001"))
				.size(), "본인 부서의 일정은 조회된다.");
		assertEquals(1, deptSchdulManageDao
				.selectDeptSchdulManageRetrieve(monthSearch("N", "USRCNFRM_CHARGER0001", EMP_DEPT)).size(), "담당자는 조회된다.");
		assertEquals(1, deptSchdulManageDao
				.selectDeptSchdulManageRetrieve(monthSearch("N", "USRCNFRM_WRITER00001", null)).size(), "등록자는 조회된다.");
		assertEquals(1, deptSchdulManageDao.selectDeptSchdulManageRetrieve(monthSearch("Y", STRANGER, null)).size(),
				"관리자는 조회된다.");
	}

	// ------------------------------------------------------------ 경조

	private CtsnnManageVO ctsnnSearch(String adminAt, String uniqId) {
		CtsnnManageVO vo = new CtsnnManageVO();
		vo.setFirstIndex(0);
		vo.setRecordCountPerPage(1000);
		if (adminAt != null) {
			vo.setAdminAt(adminAt);
			vo.setScopeUniqId(uniqId);
		}
		return vo;
	}

	@Test
	void ctsnnListIsScopedToApplicant() {
		// 같은 조건으로 다시 조회하면 MyBatis 1차 캐시가 답하므로 조건을 달리한다
		int before = ctsnnManageDAO.selectCtsnnManageListTotCnt(ctsnnSearch("Y", "before"));
		jdbc.update("INSERT INTO COMTNCTSNNMANAGE (CTSNN_ID, USER_ID, CTSNN_CODE, REQST_DE, CTSNN_NM, TRGTER_NM, BRTHDY,"
				+ " OCCRRNC_DE, RELATE, SANCTNER_ID, CONFM_AT, FRST_REGISTER_ID, FRST_REGIST_PNTTM)"
				+ " VALUES ('CTSNN_TEST0000000001', ?, '01', '20990101', ?, 'target', '19700101', '20990102', '01', ?, 'A', ?, NOW())",
				EMP, MARK, SAME_DEPT_EMP, EMP);

		assertEquals(0, ctsnnManageDAO.selectCtsnnManageList(ctsnnSearch("N", GNR)).size(), "다른 사람의 경조 신청은 조회되면 안 된다.");
		assertEquals(0, ctsnnManageDAO.selectCtsnnManageListTotCnt(ctsnnSearch("N", GNR)));
		assertEquals(0, ctsnnManageDAO.selectCtsnnManageListTotCnt(ctsnnSearch("N", SAME_DEPT_EMP)),
				"같은 부서·승인권자라도 신청 목록에는 나오지 않는다.");
		assertEquals(0, ctsnnManageDAO.selectCtsnnManageListTotCnt(ctsnnSearch(null, null)), "조회 범위가 없으면 조회되지 않아야 한다.");

		List<CtsnnManageVO> own = ctsnnManageDAO.selectCtsnnManageList(ctsnnSearch("N", EMP));
		assertEquals(1, own.size());
		assertEquals(MARK, own.get(0).getCtsnnNm());
		assertEquals(1, ctsnnManageDAO.selectCtsnnManageListTotCnt(ctsnnSearch("N", EMP)));
		assertEquals(before + 1, ctsnnManageDAO.selectCtsnnManageListTotCnt(ctsnnSearch("Y", STRANGER)), "관리자는 전체를 조회한다.");
	}

	// ------------------------------------------------------------ 포상

	private RwardManageVO rwardSearch(String adminAt, String uniqId) {
		RwardManageVO vo = new RwardManageVO();
		vo.setFirstIndex(0);
		vo.setRecordCountPerPage(1000);
		if (adminAt != null) {
			vo.setAdminAt(adminAt);
			vo.setScopeUniqId(uniqId);
		}
		return vo;
	}

	@Test
	void rwardListIsScopedToWinner() {
		int before = rwardManageDAO.selectRwardManageListTotCnt(rwardSearch("Y", "before"));
		jdbc.update("INSERT INTO COMTNRWARDMANAGE (RWARD_ID, RWARDWNR_ID, RWARD_CODE, RWARD_DE, RWARD_NM, PBLEN_CN,"
				+ " SANCTNER_ID, CONFM_AT, FRST_REGISTER_ID, FRST_REGIST_PNTTM)"
				+ " VALUES ('RWARD_TEST0000000001', ?, '01', '20990101', ?, 'reason', ?, 'A', ?, NOW())", EMP, MARK,
				SAME_DEPT_EMP, EMP);

		assertEquals(0, rwardManageDAO.selectRwardManageList(rwardSearch("N", GNR)).size(), "다른 사람의 포상은 조회되면 안 된다.");
		assertEquals(0, rwardManageDAO.selectRwardManageListTotCnt(rwardSearch("N", GNR)));
		assertEquals(0, rwardManageDAO.selectRwardManageListTotCnt(rwardSearch("N", SAME_DEPT_EMP)));
		assertEquals(0, rwardManageDAO.selectRwardManageListTotCnt(rwardSearch(null, null)), "조회 범위가 없으면 조회되지 않아야 한다.");

		List<RwardManageVO> own = rwardManageDAO.selectRwardManageList(rwardSearch("N", EMP));
		assertEquals(1, own.size());
		assertEquals(MARK, own.get(0).getRwardNm());
		assertEquals(1, rwardManageDAO.selectRwardManageListTotCnt(rwardSearch("N", EMP)));
		assertEquals(before + 1, rwardManageDAO.selectRwardManageListTotCnt(rwardSearch("Y", STRANGER)), "관리자는 전체를 조회한다.");
	}

	// ------------------------------------------------------------ 설문 응답자

	private ComOwnerScopeVO respondSearch(String uniqId, boolean admin) {
		ComDefaultVO searchVO = new ComDefaultVO();
		searchVO.setFirstIndex(0);
		searchVO.setRecordCountPerPage(1000);
		searchVO.setSearchCondition("RESPOND_NM");
		searchVO.setSearchKeyword(MARK);
		return ComOwnerScopeVO.of(searchVO, uniqId, admin);
	}

	@Test
	void respondentListIsScopedToRegistrant() {
		String templateId = "QTPL_TEST00000000001";
		String surveyId = "QSUR_TEST00000000001";
		jdbc.update("INSERT INTO COMTNQUSTNRTMPLAT (QUSTNR_TMPLAT_ID) VALUES (?)", templateId);
		jdbc.update("INSERT INTO COMTNQESTNRINFO (QUSTNR_TMPLAT_ID, QESTNR_ID, QUSTNR_SJ) VALUES (?, ?, ?)",
				templateId, surveyId, MARK);
		jdbc.update("INSERT INTO COMTNQUSTNRRESPONDINFO (QUSTNR_TMPLAT_ID, QESTNR_ID, QUSTNR_RESPOND_ID, RESPOND_NM,"
				+ " FRST_REGISTER_ID, FRST_REGIST_PNTTM) VALUES (?, ?, 'QRPD_TEST00000000001', ?, ?, NOW())",
				templateId, surveyId, MARK, EMP);

		assertEquals(0, qustnrRespondManageDao.selectQustnrRespondManageList(respondSearch(GNR, false)).size(),
				"다른 사람이 등록한 응답자 정보는 조회되면 안 된다.");
		assertEquals(0, qustnrRespondManageDao.selectQustnrRespondManageListCnt(respondSearch(GNR, false)));
		assertEquals(0, qustnrRespondManageDao.selectQustnrRespondManageListCnt(respondSearch("", false)));

		List<EgovMap> own = qustnrRespondManageDao.selectQustnrRespondManageList(respondSearch(EMP, false));
		assertEquals(1, own.size());
		assertEquals(1, qustnrRespondManageDao.selectQustnrRespondManageListCnt(respondSearch(EMP, false)));
		assertEquals(1, qustnrRespondManageDao.selectQustnrRespondManageListCnt(respondSearch(GNR, true)), "관리자는 조회된다.");
	}

	// ------------------------------------------------------------ 주소록 구성원 후보

	private AddressBookUserVO memberSearch(String adminAt, String uniqId, String orgnztId) {
		AddressBookUserVO vo = new AddressBookUserVO();
		vo.setFirstIndex(0);
		vo.setRecordCountPerPage(1000);
		vo.setSearchWrd("");
		if (adminAt != null) {
			vo.setAdminAt(adminAt);
			vo.setUniqId(uniqId);
			vo.setOrgnztId(orgnztId);
		}
		return vo;
	}

	private boolean hasMember(List<AddressBookUserVO> rows, String emplyrId) {
		for (AddressBookUserVO row : rows) {
			if (emplyrId.equals(String.valueOf(row.getEmplyrId()).trim())) {
				return true;
			}
		}
		return false;
	}

	private Map<String, Object> memberScope(String id, String adminAt, String cardAllAt, String uniqId, String orgnztId) {
		Map<String, Object> scope = new HashMap<>();
		scope.put("id", id);
		scope.put("adminAt", adminAt);
		scope.put("cardAllAt", cardAllAt);
		scope.put("uniqId", uniqId);
		scope.put("orgnztId", orgnztId);
		return scope;
	}

	@Test
	void memberCandidatesAreScopedToSelfAndOwnDept() {
		// 업무사용자: 본인과 같은 부서 직원만. 일반·기업회원은 나오지 않는다
		List<AddressBookUserVO> forEmp = addressBookDAO.selectManList(memberSearch("N", EMP, EMP_DEPT));
		assertTrue(hasMember(forEmp, "TEST1"));
		assertTrue(hasMember(forEmp, "webmaster"), "같은 부서 직원은 조회된다.");
		assertFalse(hasMember(forEmp, "USER"), "다른 회원의 연락처는 조회되면 안 된다.");
		assertFalse(hasMember(forEmp, "ENTERPRISE"));
		assertEquals(forEmp.size(), addressBookDAO.selectManListCnt(memberSearch("N", EMP, EMP_DEPT)));

		// 일반회원: 본인만
		List<AddressBookUserVO> forGnr = addressBookDAO.selectManList(memberSearch("N", GNR, null));
		assertEquals(1, forGnr.size());
		assertTrue(hasMember(forGnr, "USER"));
		assertEquals(1, addressBookDAO.selectManListCnt(memberSearch("N", GNR, null)));

		// 범위 없음·모르는 사용자: 아무도 나오지 않는다
		assertEquals(0, addressBookDAO.selectManList(memberSearch("N", STRANGER, null)).size());
		assertEquals(0, addressBookDAO.selectManListCnt(memberSearch(null, null, null)));

		// 관리자: 전체
		List<AddressBookUserVO> forAdmin = addressBookDAO.selectManList(memberSearch("Y", STRANGER, null));
		assertTrue(hasMember(forAdmin, "TEST1") && hasMember(forAdmin, "USER") && hasMember(forAdmin, "ENTERPRISE"));

		// ID 로 직접 불러올 때도 같은 기준이다
		assertNull(addressBookDAO.selectManUser(memberScope("TEST1", "N", "N", GNR, null)), "범위 밖 사용자는 ID 로도 조회되면 안 된다.");
		assertNull(addressBookDAO.selectManUser(memberScope("USER", "N", "N", EMP, EMP_DEPT)));
		assertNotNull(addressBookDAO.selectManUser(memberScope("USER", "N", "N", GNR, null)));
		assertNotNull(addressBookDAO.selectManUser(memberScope("webmaster", "N", "N", EMP, EMP_DEPT)));
		assertNotNull(addressBookDAO.selectManUser(memberScope("TEST1", "Y", "N", GNR, null)));
		assertNotNull(addressBookDAO.selectManUser("TEST1"), "내부 호출용 메서드는 종전대로 조회한다.");
	}

	@Test
	void cardCandidatesArePublicOrOwn() {
		String insert = "INSERT INTO COMTNNCRD (NCRD_ID, NM, EMAIL_ADRES, OTHBC_AT, FRST_REGIST_PNTTM, FRST_REGISTER_ID)"
				+ " VALUES (?, ?, 'a@example.com', ?, NOW(), ?)";
		jdbc.update(insert, "NCRD_TEST00000000001", MARK + "private", "N", EMP);
		jdbc.update(insert, "NCRD_TEST00000000002", MARK + "public", "Y", EMP);

		AddressBookUserVO other = memberSearch("N", GNR, null);
		other.setSearchWrd(MARK);
		List<AddressBookUserVO> forOther = addressBookDAO.selectCardList(other);
		assertEquals(1, forOther.size(), "남의 비공개 명함은 조회되면 안 된다.");
		assertEquals(MARK + "public", forOther.get(0).getNm());
		assertEquals(1, addressBookDAO.selectCardListCnt(other));

		// 명함은 관리자도 예외가 아니다(EgovAuthorizationHelper.isNcrdReadable 과 같은 기준)
		AddressBookUserVO admin = memberSearch("Y", STRANGER, null);
		admin.setSearchWrd(MARK);
		assertEquals(1, addressBookDAO.selectCardListCnt(admin));

		AddressBookUserVO owner = memberSearch("N", EMP, EMP_DEPT);
		owner.setSearchWrd(MARK);
		assertEquals(2, addressBookDAO.selectCardList(owner).size());
		assertEquals(2, addressBookDAO.selectCardListCnt(owner));

		assertNull(addressBookDAO.selectCardUser(memberScope("NCRD_TEST00000000001", "Y", "N", GNR, null)),
				"남의 비공개 명함은 ID 로도 조회되면 안 된다.");
		assertNotNull(addressBookDAO.selectCardUser(memberScope("NCRD_TEST00000000002", "N", "N", GNR, null)));
		assertNotNull(addressBookDAO.selectCardUser(memberScope("NCRD_TEST00000000001", "N", "N", EMP, null)));
		assertNotNull(addressBookDAO.selectCardUser(memberScope("NCRD_TEST00000000001", "N", "Y", GNR, null)),
				"본인 주소록에 이미 저장된 명함은 다시 불러올 수 있다.");
		assertNotNull(addressBookDAO.selectCardUser("NCRD_TEST00000000001"));
	}
}
