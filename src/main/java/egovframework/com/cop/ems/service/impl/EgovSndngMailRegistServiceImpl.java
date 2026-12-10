package egovframework.com.cop.ems.service.impl;

import java.io.File;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.cmmn.EgovAbstractServiceImpl;
import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.egovframe.rte.fdl.cmmn.exception.FdlException;
import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.springframework.stereotype.Service;

import egovframework.com.cmm.service.EgovFileMngService;
import egovframework.com.cmm.service.FileVO;
import egovframework.com.cmm.service.Globals;
import egovframework.com.cop.ems.service.AtchmnFileVO;
import egovframework.com.cop.ems.service.EgovSndngMailRegistService;
import egovframework.com.cop.ems.service.EgovSndngMailService;
import egovframework.com.cop.ems.service.SndngMailVO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import egovframework.com.utl.sim.service.EgovXMLDoc;
import jakarta.annotation.Resource;

/**
 * 발송메일등록, 발송요청XML파일 생성하는 비즈니스 구현 클래스
 * 
 * @author 공통서비스 개발팀 박지욱
 * @since 2009.03.12
 * @version 1.0
 * @see
 * 
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.03.12  박지욱          최초 생성
 *   2011.07.27  서준식          메일 발송내역 DB 저장시 첨부파일이 없으면 NULL로 변경
 *   2011.12.06  이기하          메일 첨부파일이 기능 추가
 *   2015.02.02  표준프레임워크     메일 첨부파일 오류 수정
 *   2025.06.03  이백행          PMD로 소프트웨어 보안약점 진단하고 제거하기-SimplifyBooleanExpressions(부울 표현식 단순화)
 *   2026.12.10  개발팀          KISA 보안취약점 조치(KVE-2026-3639) - 발송 본문과 기록용 본문 분리
 *
 *      </pre>
 */
@Service("sndngMailRegistService")
public class EgovSndngMailRegistServiceImpl extends EgovAbstractServiceImpl implements EgovSndngMailRegistService {

	/** SndngMailRegistDAO */
	@Resource(name = "sndngMailRegistDAO")
	private SndngMailRegistDAO sndngMailRegistDAO;

	/** Message ID Generation */
	@Resource(name = "egovMailMsgIdGnrService")
	private EgovIdGnrService egovMailMsgIdGnrService;

	@Resource(name = "egovSndngMailService")
	private EgovSndngMailService egovSndngMailService;

	@Resource(name = "EgovFileMngService")
	private EgovFileMngService fileService;

	/**
	 * 발송할 메일을 등록한다
	 * 
	 * @param vo SndngMailVO
	 * @return boolean
	 */
	@Override
	public boolean insertSndngMail(SndngMailVO vo) {
		return insertSndngMail(vo, vo.getEmailCn());
	}

	/**
	 * 발송할 메일을 등록한다. 발송 기록(DB·요청 XML)에는 recordEmailCn 을 남기고, 수신자에게는 vo 의 본문을 보낸다.
	 * 2026.12.10 KISA 보안취약점 조치 - 임시 비밀번호가 발송 기록에 평문으로 남지 않게 한다.
	 * 
	 * @param vo            SndngMailVO
	 * @param recordEmailCn 발송 기록에 저장할 본문
	 * @return boolean
	 */
	@Override
	public boolean insertSndngMail(SndngMailVO vo, String recordEmailCn) {
		// KISA 보안약점 조치 (2018-10-29, 윤창원)
		String recptnPersons = EgovStringUtil.isNullToString(vo.getRecptnPerson()).replaceAll(" ", "");
		String[] recptnPersonList = recptnPersons.split(";");

		for (int j = 0; j < recptnPersonList.length; j++) {

			// 1-0.메세지ID를 생성한다.
			String mssageId;
			try {
				mssageId = egovMailMsgIdGnrService.getNextStringId();
			} catch (FdlException e) {
				throw new BaseRuntimeException(e);
			}

			// 1-1.발송메일 데이터를 만든다.
			SndngMailVO mailVO = new SndngMailVO();
			mailVO.setMssageId(mssageId);
			mailVO.setDsptchPerson(vo.getDsptchPerson());
			mailVO.setRecptnPerson(recptnPersonList[j]);
			mailVO.setSj(vo.getSj());
			// mailVO.setEmailCn(EgovStringUtil.checkHtmlView(vo.getEmailCn()));
			mailVO.setEmailCn(recordEmailCn); // 발송 기록에 남길 본문
			mailVO.setSndngResultCode("R"); // 발송결과 요청

			if (vo.getAtchFileId() == null || vo.getAtchFileId().equals("")) {
				mailVO.setAtchFileId(null);
				mailVO.setFileStreCours(null);
				mailVO.setOrignlFileNm(null);
			} else {
				FileVO fileVO = new FileVO();
				fileVO.setAtchFileId(vo.getAtchFileId());
				fileVO.setFileSn("0");
				FileVO fvo = fileService.selectFileInf(fileVO);

				File uFile = new File(fvo.getFileStreCours(), fvo.getStreFileNm());

				mailVO.setAtchFileId(vo.getAtchFileId());
				mailVO.setFileStreCours(uFile.getPath());
				mailVO.setOrignlFileNm(vo.getOrignlFileNm());
			}

			// 1-3.발송메일을 등록한다.
			sndngMailRegistDAO.insertSndngMail(mailVO);

			// 1-4.메일을 발송한다. 보내는 동안만 실제 본문으로 바꾸고, 이후(요청 XML)에는 기록용 본문을 쓴다.
			mailVO.setEmailCn(vo.getEmailCn());
			boolean sendingMailResult;
			try {
				sendingMailResult = egovSndngMailService.sndngMail(mailVO);
			} finally {
				mailVO.setEmailCn(recordEmailCn);
			}

			if (!sendingMailResult) {
				mailVO.setSndngResultCode("F"); // 발송결과 실패
				sndngMailRegistDAO.updateSndngMail(mailVO); // 발송상태를 DB에 업데이트 한다.
				return false;
			}

			// 1-5.발송메일 요청XML 파일을 생성한다.
			// 메일은 이미 발송됐으므로 기록 파일을 남기지 못해도 발송 실패로 돌리지 않는다. (발송결과코드는 요청(R)으로 남는다)
			try {
				trnsmitXmlData(mailVO);
			} catch (RuntimeException e) {
				egovLogger.error("[{}] 발송메일 요청XML 저장 실패 : {}", e.getClass().getName(), mailVO.getMssageId());
			}
		}
		return true;
	}

	/**
	 * 발송할 메일을 XML파일로 만들어 저장한다.
	 * 
	 * @param vo SndngMailVO
	 * @return boolean
	 */
	@Override
	public boolean trnsmitXmlData(SndngMailVO vo) {

		// 1. 첨부파일 목록 (원파일명, 저장파일명)
		String orignlFileList = "";
		String streFileList = "";
		List<AtchmnFileVO> atchmnFileList = sndngMailRegistDAO.selectAtchmnFileList(vo);
		for (int i = 0; i < atchmnFileList.size(); i++) {
			AtchmnFileVO fileVO = atchmnFileList.get(i);
			String orignlFile = fileVO.getOrignlFileNm();
			String streFile = fileVO.getFileStreCours() + fileVO.getStreFileNm();
			orignlFileList += orignlFile + ";";
			streFileList += streFile + ";";
		}

		// 2. XML데이터를 만든다. (요소 순서는 sndng_mail.xsd 와 같다)
		Map<String, String> mailElement = new LinkedHashMap<>();
		mailElement.put("mssageId", vo.getMssageId());
		mailElement.put("dsptchPerson", vo.getDsptchPerson());
		mailElement.put("recptnPerson", vo.getRecptnPerson());
		mailElement.put("sj", vo.getSj());
		mailElement.put("emailCn", vo.getEmailCn());
		mailElement.put("sndngResultCode", vo.getSndngResultCode());
		mailElement.put("orignlFileList", orignlFileList);
		mailElement.put("streFileList", streFileList);

		// 2. XML파일로 저장한다.
		String xmlFile = Globals.MAIL_REQUEST_PATH + vo.getMssageId() + ".xml";
		boolean result = EgovXMLDoc.writeElementsToXML("sndngMail", mailElement, xmlFile);
		if (result) {
			recptnXmlData(xmlFile);
		}
		return result;
	}

	/**
	 * 발송메일 발송결과 XML파일을 읽어 발송결과코드에 수정한다.
	 * 
	 * @param xml String
	 * @return boolean
	 */
	@Override
	public boolean recptnXmlData(String xmlFile) {

		// 1. XML파일에서 발송결과코드를 가져온다.
		Map<String, String> mailElement = EgovXMLDoc.readElementsFromXML(xmlFile);
		if (mailElement == null || EgovStringUtil.isNullToString(mailElement.get("mssageId")).isEmpty()) {
			// 파일을 찾지 못했거나 메세지ID 가 없는 경우 더 이상 진행하지 않는다.
			return false;
		}

		SndngMailVO sndngMailVO = new SndngMailVO();
		sndngMailVO.setMssageId(mailElement.get("mssageId"));
		sndngMailVO.setSndngResultCode("C"); // 발송결과 완료

		// 2. DB에 업데이트 한다.
		sndngMailRegistDAO.updateSndngMail(sndngMailVO);

		return true;
	}
}
