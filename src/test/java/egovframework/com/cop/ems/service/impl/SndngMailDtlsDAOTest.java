package egovframework.com.cop.ems.service.impl;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.apache.commons.lang3.StringUtils;
import org.egovframe.rte.fdl.cmmn.exception.FdlException;
import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.context.annotation.ComponentScan;
import org.springframework.context.annotation.ComponentScan.Filter;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.FilterType;
import org.springframework.context.annotation.Import;
import org.springframework.context.annotation.ImportResource;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.test.context.ContextConfiguration;
import org.springframework.web.multipart.MultipartFile;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.config.EgovConfigCryptoTest;
import egovframework.com.cmm.service.EgovFileMngService;
import egovframework.com.cmm.service.EgovFileMngUtil;
import egovframework.com.cmm.service.FileVO;
import egovframework.com.cmm.service.impl.EgovFileMngServiceImpl;
import egovframework.com.cmm.service.impl.FileManageDAO;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.ems.service.SndngMailSearchVO;
import egovframework.com.cop.ems.service.SndngMailVO;
import egovframework.com.test.EgovTestAbstractDAO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import lombok.extern.slf4j.Slf4j;

/**
 * 발송메일 내역 조회 DAO 단위 테스트
 *
 * @author 주레피
 *
 */

@ContextConfiguration(classes = { EgovTestAbstractDAO.class, SndngMailDtlsDAOTest.class, })

@Configuration

@ImportResource({

		"classpath*:egovframework/spring/com/idgn/context-idgn-MailMsg.xml",

		"classpath*:egovframework/spring/com/idgn/context-idgn-File.xml",

		"classpath*:egovframework/spring/com/idgn/context-idgn-FileSysMntrng.xml",

})

@Import(EgovConfigCryptoTest.class)

@ComponentScan(

		useDefaultFilters = false,

		basePackages = {

				"egovframework.com.cop.ems.service.impl",

				"egovframework.com.cmm.service",

		},

		includeFilters = {

				@Filter(

						type = FilterType.ASSIGNABLE_TYPE,

						classes = {

								EgovFileMngServiceImpl.class,

								EgovFileMngUtil.class,

								FileManageDAO.class,

								SndngMailRegistDAO.class,

								SndngMailDtlsDAO.class,

						}

				)

		}

)

@Slf4j
public class SndngMailDtlsDAOTest extends EgovTestAbstractDAO {
	/** EgovFileMngService */
	@Autowired
	@Qualifier("EgovFileMngService")
	private EgovFileMngService fileMngService;

	/** EgovFileMngUtil */
	@Autowired
	@Qualifier("EgovFileMngUtil")
	private EgovFileMngUtil fileUtil;

	/** 테스트가 저장소에 쓴 첨부파일 정리 (DB 는 롤백되지만 파일은 남는다) */
	private final egovframework.com.test.EgovTestUploadCleaner uploadCleaner = new egovframework.com.test.EgovTestUploadCleaner();

	@org.junit.jupiter.api.AfterEach
	void cleanUploadedFiles() {
		uploadCleaner.clean();
	}

	/** File ID Generation */
	@Autowired
	@Qualifier("egovFileIdGnrService")
	private EgovIdGnrService egovFileIdGnrService;

	/** Message ID Generation */
	@Autowired
	@Qualifier("egovMailMsgIdGnrService")
	private EgovIdGnrService egovMailMsgIdGnrService;

	/** SndngMailRegistDAO */
	@Autowired
	private SndngMailRegistDAO sndngMailRegistDAO;

	/** SndngMailRegistDAO */
	@Autowired
	private SndngMailDtlsDAO sndngMailDtlsDAO;

	/**
	 * 첨부파일(Mocking) 데이터 생성
	 *
	 */
	private MockMultipartFile getMockMultipartFile(String fileName, String contentType, String path)
			throws IOException {
		FileInputStream fileInputStream = new FileInputStream(new File(path));
		return new MockMultipartFile(fileName, fileName + "." + contentType, contentType, fileInputStream);
	}

	/**
	 * 메일, 첨부파일 데이터 생성
	 *
	 */
	private void testData(final SndngMailVO sndngMailVO, final LoginVO loginVO) {
		// 메시지ID 설정
		String mssageId = "";
		try {
			mssageId = egovMailMsgIdGnrService.getNextStringId();
		} catch (FdlException eFdl) {
			log.error("FdlException egovMailMsgIdGnrService");
			fail("FdlException egovMailMsgIdGnrService");
		}
		sndngMailVO.setMssageId(mssageId);
		/**
		 * 발송결과코드(CDK-COM-024) 설정 R 요청 F 실패 C 완료
		 **/
		if (StringUtils.defaultIfBlank(sndngMailVO.getSndngResultCode(), "").isEmpty()) {
			sndngMailVO.setSndngResultCode("C");
		}
		sndngMailVO.setSj("[테스트메일] 단위 테스트"); // 제목 설정

		List<FileVO> _result = new ArrayList<FileVO>();
		String _atchFileId = "";
		MockMultipartFile mockMultipartFile = null;
		try {
			// 이미 존재하는 sample.png 파일로 첨부파일 mocking
			mockMultipartFile = getMockMultipartFile("sample.png", "png",
					"src/test/resources/egovframework/data/sample.png");
		} catch (IOException eIO) {
			log.error("IOException MultipartFile create");
			fail("IOException MultipartFile create");
		}

		final Map<String, MultipartFile> files = new HashMap<String, MultipartFile>();
		files.put("sample.png", mockMultipartFile);

		// 첨부파일 생성
		try {
			_result = fileUtil.parseFileInf(files, "MSG_", 0, "", "");
			uploadCleaner.track(_result);
			_atchFileId = fileMngService.insertFileInfs(_result);
		} catch (Exception e) {
			log.error("Exception Mail attach file insert");
			fail("Exception test sndngMailVO attach file insert");
		} // 파일이 생성되고나면 생성된 첨부파일 ID를 리턴한다.

		String orignlFileList = "";
		for (int i = 0; i < _result.size(); i++) {
			FileVO fileVO = _result.get(i);
			orignlFileList = fileVO.getOrignlFileNm();
		}

		// 발신자 설정
		sndngMailVO.setDsptchPerson(loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getId()));
		// 수신자 설정
		sndngMailVO.setRecptnPerson("open.egovframe@gmail.com"); // 수신자 설정
		sndngMailVO.setAtchFileId(_atchFileId); // 첨부파일ID 설정
		// 첨부파일명 설정
		sndngMailVO.setOrignlFileNm(orignlFileList);

		// 발송메일을 등록
		try {
			sndngMailRegistDAO.insertSndngMail(sndngMailVO);
		} catch (Exception e) {
			log.error("Exception test sndngMailVO insert");
			fail("Exception test sndngMailVO insert");
		}
	}

	/**
	 * 발송메일 목록 조회 테스트
	 */
	@Test
	public void testSelectSndngMailList() {
		// given
		final SndngMailVO sndngMailVO = new SndngMailVO();
		sndngMailVO.setSndngResultCode("C"); // 발송결과코드를 '요청'으로 설정
		final LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		testData(sndngMailVO, loginVO);

		// when
		SndngMailSearchVO comDefaultVO = new SndngMailSearchVO();
		comDefaultVO.setAdminSearch(true); // 관리자 조회(전체)
		comDefaultVO.setFirstIndex(0);
		List<SndngMailVO> resultList = new ArrayList<SndngMailVO>();
		try {
			resultList = sndngMailDtlsDAO.selectSndngMailList(comDefaultVO);
			for (SndngMailVO result : resultList) {
				if (log.isDebugEnabled()) {
					log.debug("sndngMailVO, result = {}, {}", sndngMailVO, result);
					log.debug("getMssageId = {}, {}", sndngMailVO.getMssageId(), result.getMssageId());
					log.debug("getSndngResultCode = {}, {}", sndngMailVO.getSndngResultCode(),
							result.getSndngResultCode());
				}
			}
		} catch (Exception e) {
			log.error("Exception selectSndngMailList");
			fail("Exception selectSndngMailList");
			// error(e);
		}

		// then
		assert1(sndngMailVO, resultList);
	}

	private void assert1(final SndngMailVO sndngMailVO, final List<SndngMailVO> resultList) {
		assertTrue(0 < resultList.size(), egovMessageSource.getMessage(FAIL_COMMON_SELECT));

		assertEquals(sndngMailVO.getMssageId(), resultList.get(0).getMssageId(),
				egovMessageSource.getMessage(FAIL_COMMON_SELECT));
		assertEquals("C", sndngMailVO.getSndngResultCode(), egovMessageSource.getMessage(FAIL_COMMON_SELECT));
		assertEquals("완료", resultList.get(0).getSndngResultCode(), egovMessageSource.getMessage(FAIL_COMMON_SELECT));
	}

	/**
	 * 발송메일 총건수 조회 테스트
	 */

	@Test
	void testSelectSndngMailListTotCnt() {
		// given
		final SndngMailVO sndngMailVO = new SndngMailVO();
		sndngMailVO.setSndngResultCode("C"); // 발송결과코드를 '요청'으로 설정
		final LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		testData(sndngMailVO, loginVO);

		// when
		SndngMailSearchVO comDefaultVO = new SndngMailSearchVO();
		comDefaultVO.setAdminSearch(true); // 관리자 조회(전체)
		int result = 0;
		try {
			result = sndngMailDtlsDAO.selectSndngMailListTotCnt(comDefaultVO);
			if (log.isDebugEnabled()) {
				log.debug("sndngMailVO, result = {}, {}", sndngMailVO, result);
			}
		} catch (Exception e) {
			log.error("Exception selectSndngMailListCnt");
			fail("Exception selectSndngMailListCnt");
			// error(e);
		}

		// then
		assertEquals(1, result, egovMessageSource.getMessage(FAIL_COMMON_SELECT));
	}

	// ------------------------------------------------------------------
	// 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) - 목록·건수 조회 범위
	// ------------------------------------------------------------------

	private static final String SECRET_BODY = "고객님의 임시 비밀번호는 ab1cd2ef 입니다.";

	/** 다른 사람(webmaster)이 보낸, 본문에 비밀 값이 든 메일을 넣는다. */
	private String insertOtherSendersMail() {
		SndngMailVO other = new SndngMailVO();
		try {
			other.setMssageId(egovMailMsgIdGnrService.getNextStringId());
		} catch (FdlException e) {
			fail("FdlException egovMailMsgIdGnrService");
		}
		other.setDsptchPerson("webmaster");
		other.setRecptnPerson("victim@example.com");
		other.setSj("[MOIS] 임시 비밀번호를 발송했습니다.");
		other.setEmailCn(SECRET_BODY);
		other.setSndngResultCode("F");
		sndngMailRegistDAO.insertSndngMail(other);
		return other.getMssageId();
	}

	private SndngMailSearchVO scopeOf(String dsptchPerson, boolean adminSearch) {
		SndngMailSearchVO searchVO = new SndngMailSearchVO();
		searchVO.setFirstIndex(0);
		searchVO.setRecordCountPerPage(100);
		searchVO.setDsptchPerson(dsptchPerson);
		searchVO.setAdminSearch(adminSearch);
		return searchVO;
	}

	private boolean contains(List<SndngMailVO> list, String mssageId) {
		for (SndngMailVO vo : list) {
			if (mssageId.equals(vo.getMssageId())) {
				return true;
			}
		}
		return false;
	}

	/**
	 * 관리자가 아니면 다른 사람이 보낸 메일은 목록·건수에 나오지 않는다. 본문 검색으로도 걸리지 않는다.
	 */
	@Test
	void otherSendersMailIsNotListedForNonAdmin() {
		String otherMssageId = insertOtherSendersMail();

		SndngMailSearchVO all = scopeOf("attacker01", false);
		assertFalse(contains(sndngMailDtlsDAO.selectSndngMailList(all), otherMssageId));
		assertEquals(0, sndngMailDtlsDAO.selectSndngMailListTotCnt(all));

		// 신고서의 본문 검색(searchCondition=2) - 일치하는 접두어를 넣어도 0건이어야 한다
		SndngMailSearchVO bodySearch = scopeOf("attacker01", false);
		bodySearch.setSearchCondition("2");
		bodySearch.setSearchKeyword("고객님의 임시 비밀번호는 a");
		assertFalse(contains(sndngMailDtlsDAO.selectSndngMailList(bodySearch), otherMssageId));
		assertEquals(0, sndngMailDtlsDAO.selectSndngMailListTotCnt(bodySearch));
	}

	/**
	 * 보낸 사람 본인과 관리자에게는 조회된다.
	 */
	@Test
	void mailIsListedForSenderAndAdmin() {
		String otherMssageId = insertOtherSendersMail();

		SndngMailSearchVO owner = scopeOf("webmaster", false);
		assertTrue(contains(sndngMailDtlsDAO.selectSndngMailList(owner), otherMssageId));
		assertEquals(1, sndngMailDtlsDAO.selectSndngMailListTotCnt(owner));

		SndngMailSearchVO admin = scopeOf("someAdmin", true);
		assertTrue(contains(sndngMailDtlsDAO.selectSndngMailList(admin), otherMssageId));
		assertEquals(1, sndngMailDtlsDAO.selectSndngMailListTotCnt(admin));
	}

}
