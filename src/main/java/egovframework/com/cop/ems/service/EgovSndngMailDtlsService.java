package egovframework.com.cop.ems.service;

import java.util.List;


/**
 * 발송메일 내역을 조회하는 비즈니스 인터페이스 클래스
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
public interface EgovSndngMailDtlsService {

	/**
	 * 발송메일 목록을 조회한다.
	 * @param vo SndngMailSearchVO 조회 조건과 조회 범위(보낸 사람 본인 또는 관리자)
	 * @return List
	 */
	List<SndngMailVO> selectSndngMailList(SndngMailSearchVO vo);

	/**
	 * 발송메일 총건수를 조회한다.
	 * @param vo SndngMailSearchVO 조회 조건과 조회 범위(보낸 사람 본인 또는 관리자)
	 * @return int
	 */
	int selectSndngMailListTotCnt(SndngMailSearchVO vo);

	/**
	 * 발송메일을 삭제한다.
	 * @param vo SndngMailVO
	 */
	void deleteSndngMailList(SndngMailVO vo);
}
