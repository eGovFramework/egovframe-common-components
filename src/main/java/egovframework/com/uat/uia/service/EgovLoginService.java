package egovframework.com.uat.uia.service;

import java.util.Map;

import egovframework.com.cmm.LoginVO;

/**
 * EgovLoginService 클래스
 * 
 * <p>
 * 일반 로그인, 인증서 로그인을 처리하는 비즈니스 인터페이스 클래스
 * </p>
 * 
 * @author 공통서비스 개발팀 박지욱
 * @since 2009.03.06
 * @version 1.0
 * @see
 *  
 * <pre>
 * << 개정이력(Modification Information) >>
 * 
 *  수정일               수정자            수정내용
 *  ----------   --------   ---------------------------
 *  2009.03.06   박지욱            최초 생성 
 *  2011.08.26   서준식            EsntlId를 이용한 로그인 추가
 *  2017.07.21   장동한            로그인인증제한 작업
 *  2020.07.08   신용호            비밀번호를 수정한후 경과한 날짜 조회
 *  2021.05.30   정진오            디지털원패스 인증 회원 조회
 *  </pre>
 */
public interface EgovLoginService {
	
	/**
     * 2011.08.26
	 * EsntlId를 이용한 로그인을 처리한다
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
    public LoginVO actionLoginByEsntlId(LoginVO vo) throws Exception;
	
	/**
	 * 일반 로그인을 처리한다
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
    LoginVO actionLogin(LoginVO vo) throws Exception;
    
    /**
	 * 인증서 로그인을 처리한다
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
    LoginVO actionCrtfctLogin(LoginVO vo) throws Exception;
    
    /**
	 * 아이디를 찾는다.
	 * @param vo LoginVO
	 * @return LoginVO
	 * @exception Exception
	 */
    LoginVO searchId(LoginVO vo) throws Exception;
    
    /**
	 * 비밀번호를 찾는다.
	 * @param vo LoginVO
	 * @return boolean
	 * @exception Exception
	 */
    boolean searchPassword(LoginVO vo) throws Exception;
    
    
    /**
	 * 로그인인증제한을 처리한다.
	 * @param vo LoginVO
	 * @param Map mapLockUserInfo
	 * @return String
	 * @exception Exception
	 */
    String processLoginIncorrect(LoginVO vo, Map<?,?> mapLockUserInfo) throws Exception;
    
    /**
	 * 로그인인증제한을 조회한다.
	 * @param vo LoginVO
	 * @return Map
	 * @exception Exception
	 */
    Map<?,?> selectLoginIncorrect(LoginVO vo) throws Exception;

    /**
	 * 비밀번호를 수정한후 경과한 날짜를 조회한다.
	 * @param vo LoginVO
	 * @return int
	 */    
    int selectPassedDayChangePWD(LoginVO vo);

	/**
	 * 로그인 사용자가 비밀번호 찾기로 발급된 임시 비밀번호를 아직 쓰고 있는지 확인한다. (2026.12.10 KVE-2026-3639)
	 * @param user 로그인 사용자(id, userSe)
	 * @return 쓰고 있으면 true
	 * @exception Exception
	 */
    boolean isTemporaryPasswordInUse(LoginVO user) throws Exception;

	/**
	 * 임시 비밀번호를 새 비밀번호로 바꾼다. (2026.12.10 KVE-2026-3639)
	 * @param user 로그인 사용자(id, userSe)
	 * @param tmprPassword 메일로 받은 임시 비밀번호
	 * @param newPassword 새 비밀번호
	 * @return 성공하면 null, 실패하면 메시지 코드
	 * @exception Exception
	 */
    String changeTemporaryPassword(LoginVO user, String tmprPassword, String newPassword) throws Exception;

	/**
	 * 디지털원패스 인증 회원 조회한다.
	 * @param id
	 * @return LoginVO
	 * @exception Exception
	 */
    LoginVO onepassLogin(String id) throws Exception;
}
