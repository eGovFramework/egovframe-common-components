package egovframework.com.cop.ems.service;

/**
 * 발송메일등록, 발송요청XML파일 생성하는 비즈니스 인터페이스 클래스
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
public interface EgovSndngMailRegistService {

	/**
	 * 발송할 메일을 등록한다
	 * @param vo SndngMailVO
	 * @return boolean
	 */
	boolean insertSndngMail(SndngMailVO vo);

	/**
	 * 발송할 메일을 등록한다. 실제로 보내는 본문과 발송 기록(DB·요청 XML)에 남기는 본문을 따로 받는다.
	 * 임시 비밀번호처럼 기록에 남기면 안 되는 값을 메일로 보낼 때 쓴다.
	 * @param vo SndngMailVO - emailCn 은 수신자에게 보내는 본문
	 * @param recordEmailCn 발송 기록에 저장할 본문
	 * @return boolean
	 */
	boolean insertSndngMail(SndngMailVO vo, String recordEmailCn);

	/**
	 * 발송할 메일을 XML파일로 만들어 저장한다.
	 * @param vo SndngMailVO
	 * @return boolean
	 */
	public boolean trnsmitXmlData(SndngMailVO vo);

	/**
	 * 발송메일 발송결과 XML파일을 읽어 발송결과코드에 수정한다.
	 * @param xml String
	 * @return boolean
	 */
	public boolean recptnXmlData(String xml);
}
