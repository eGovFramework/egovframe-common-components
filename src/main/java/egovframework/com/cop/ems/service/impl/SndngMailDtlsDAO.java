package egovframework.com.cop.ems.service.impl;

import java.util.List;

import org.springframework.stereotype.Repository;

import egovframework.com.cop.ems.service.SndngMailSearchVO;
import egovframework.com.cmm.service.impl.EgovComAbstractDAO;
import egovframework.com.cop.ems.service.SndngMailVO;

/**
 * 발송메일 내역을 조회하는 DAO 클래스
 * 
 * @author 공통서비스 개발팀 박지욱
 * @since 2009.03.12
 * @version 1.0
 * @see
 *
 *      <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일         수정자       수정내용
 *  ----------    --------    ---------------------------
 *  2009.03.12     박지욱       최초 생성
 *  2026.06.12     오민영       2026년 컨트리뷰션 불필요한 예외 제거
 *  2026.12.10     개발팀       KISA 보안취약점 조치 - 목록·건수 조회 범위(보낸 사람 본인 또는 관리자) 적용
 *
 *      </pre>
 */
@Repository("sndngMailDtlsDAO")
public class SndngMailDtlsDAO extends EgovComAbstractDAO {

	/**
	 * 발송메일 목록을 조회한다.
	 * 
	 * @param vo SndngMailSearchVO
	 * @return List
	 */
	public List<SndngMailVO> selectSndngMailList(SndngMailSearchVO vo) {
		return selectList("SndngMailDtlsDAO.selectSndngMailList_D", vo);
	}

	/**
	 * 발송메일 총건수를 조회한다.
	 * 
	 * @param vo SndngMailSearchVO
	 * @return int
	 */
	public int selectSndngMailListTotCnt(SndngMailSearchVO vo) {
		return (Integer) selectOne("SndngMailDtlsDAO.selectSndngMailListTotCnt_S", vo);
	}
}
