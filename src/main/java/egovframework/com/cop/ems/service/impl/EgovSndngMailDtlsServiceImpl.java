package egovframework.com.cop.ems.service.impl;

import java.util.ArrayList;
import java.util.List;

import org.egovframe.rte.fdl.cmmn.EgovAbstractServiceImpl;
import org.springframework.stereotype.Service;

import egovframework.com.cop.ems.service.SndngMailSearchVO;
import egovframework.com.cop.ems.service.EgovSndngMailDetailService;
import egovframework.com.cop.ems.service.EgovSndngMailDtlsService;
import egovframework.com.cop.ems.service.SndngMailVO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import jakarta.annotation.Resource;

/**
 * 발송메일 내역을 조회하는 비즈니스 구현 클래스
 * @author 공통서비스 개발팀 박지욱
 * @since 2009.03.12
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자          수정내용
 *  -------    --------    ---------------------------
 *  2009.03.12  박지욱          최초 생성
 *
 *  </pre>
 */
@Service("sndngMailDtlsService")
public class EgovSndngMailDtlsServiceImpl extends EgovAbstractServiceImpl implements EgovSndngMailDtlsService {

	@Resource(name = "sndngMailDtlsDAO")
	private SndngMailDtlsDAO sndngMailDtlsDAO;

	@Resource(name = "sndngMailDetailService")
	private EgovSndngMailDetailService sndngMailDetailService;

	/**
	 * 발송메일 목록을 조회한다.
	 * @param vo SndngMailSearchVO
	 * @return List
	 */
	@Override
	public List<SndngMailVO> selectSndngMailList(SndngMailSearchVO vo) {
		// 2026.12.10 KISA 보안취약점 조치 - 조회 범위(보낸 사람 본인 또는 관리자)가 없으면 조회하지 않는다.
		if (vo == null || !vo.hasScope()) {
			return new ArrayList<>();
		}
		return sndngMailDtlsDAO.selectSndngMailList(vo);
	}

	/**
	 * 발송메일 총건수를 조회한다.
	 * @param vo SndngMailSearchVO
	 * @return int
	 */
	@Override
	public int selectSndngMailListTotCnt(SndngMailSearchVO vo) {
		// 2026.12.10 KISA 보안취약점 조치 - 조회 범위(보낸 사람 본인 또는 관리자)가 없으면 조회하지 않는다.
		if (vo == null || !vo.hasScope()) {
			return 0;
		}
		return sndngMailDtlsDAO.selectSndngMailListTotCnt(vo);
	}

	/**
	 * 발송메일을 삭제한다.
	 * @param vo SndngMailVO
	 */
	@Override
	public void deleteSndngMailList(SndngMailVO vo) {

		// 1. 발송메일을 삭제한다.
		String[] sbuf = EgovStringUtil.split(vo.getMssageId(), ",");
		for (String element : sbuf) {
			SndngMailVO sndngMailVO = new SndngMailVO();
			sndngMailVO.setMssageId(element);
			sndngMailDetailService.deleteSndngMail(sndngMailVO);
		}

		// 2. 첨부파일을 삭제한다.
		if (vo.getAtchFileIdList() != null) {//KISA 보안약점 조치 (2018-10-29, 윤창원)
			String[] fbuf = EgovStringUtil.split(vo.getAtchFileIdList(), ",");
			for (String element : fbuf) {
				SndngMailVO sndngMailVO = new SndngMailVO();
				sndngMailVO.setAtchFileId(element);
				sndngMailDetailService.deleteAtchmnFile(sndngMailVO);
			}
		}
	}
}
