package egovframework.com.uat.uia.service.impl;

import java.util.Map;

import org.springframework.stereotype.Repository;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.impl.EgovComAbstractDAO;

/**
 * 일반 로그인, 인증서 로그인을 처리하는 DAO 클래스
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
 *  2026.06.17   이백행            [2026년 컨트리뷰션] 불필요한 예외 제거
 *  </pre>
 */
@Repository("loginDAO")
public class LoginDAO extends EgovComAbstractDAO {

    /**
     * 2011.08.26
	 * EsntlId를 이용한 로그인을 처리한다
	 * @param vo LoginVO
	 * @return LoginVO
	 */
    public LoginVO actionLoginByEsntlId(LoginVO vo) {
    	return (LoginVO)selectOne("LoginUsr.ssoLoginByEsntlId", vo);
    }

	/**
	 * 일반 로그인을 처리한다
	 * @param vo LoginVO
	 * @return LoginVO
	 */
    public LoginVO actionLogin(LoginVO vo) {
    	return (LoginVO)selectOne("LoginUsr.actionLogin", vo);
    }

    /**
	 * 인증서 로그인을 처리한다
	 * @param vo LoginVO
	 * @return LoginVO
	 */
    public LoginVO actionCrtfctLogin(LoginVO vo) {

    	return (LoginVO)selectOne("LoginUsr.actionCrtfctLogin", vo);
    }

    /**
	 * 아이디를 찾는다.
	 * @param vo LoginVO
	 * @return LoginVO
	 */
    public LoginVO searchId(LoginVO vo) {

    	return (LoginVO)selectOne("LoginUsr.searchId", vo);
    }

    /**
	 * 비밀번호를 찾는다.
	 * @param vo LoginVO
	 * @return LoginVO
	 */
    public LoginVO searchPassword(LoginVO vo) {

    	return (LoginVO)selectOne("LoginUsr.searchPassword", vo);
    }

    /**
	 * 변경된 비밀번호를 저장한다.
	 * @param vo LoginVO
	 */
    public void updatePassword(LoginVO vo) {
    	update("LoginUsr.updatePassword", vo);
    }
    
    
    /**
	 * 로그인인증제한 내역을 조회한다.
	 * @param vo LoginVO
	 * @return LoginVO
	 */
	public Map<?,?> selectLoginIncorrect(LoginVO vo) {
    	return (Map<?,?>)selectOne("LoginUsr.selectLoginIncorrect", vo);
    }

    /**
	 * 로그인인증제한 내역을 업데이트 한다.
	 * @param vo LoginVO
	 * @return vod
	 */
    public void updateLoginIncorrect(Map<?,?> map) {
    	update("LoginUsr.updateLoginIncorrect"+map.get("USER_SE"), map);
    }
    
    /**
	 * 비밀번호를 수정한후 경과한 날짜를 조회한다.
	 * @param vo LoginVO
	 * @return LoginVO
	 */
    public int selectPassedDayChangePWD(LoginVO vo) {
    	Integer passedDay = (Integer) selectOne("LoginUsr.selectPassedDayChangePWD", vo);
    	return passedDay == null ? 0 : passedDay;
    }

	/**
	 * 디지털원패스 인증 회원 조회한다.
	 * @param id
	 * @return LoginVO
	 */
    public LoginVO onepassLogin(String id) {
    	return (LoginVO)selectOne("LoginUsr.onepassLogin", id);
    }

	/**
	 * 임시 비밀번호 발급 내역을 조회한다. (2026.12.10 KVE-2026-3639)
	 * @param map userSe, id
	 * @return password(암호문), expirePnttm(yyyyMMddHHmmss). 없으면 null
	 */
    public Map<?,?> selectTmprPassword(Map<?,?> map) {
    	return (Map<?,?>)selectOne("LoginUsr.selectTmprPassword", map);
    }

	/**
	 * 임시 비밀번호 발급 내역을 등록한다.
	 * @param map userSe, id, password, issuPnttm, expirePnttm
	 */
    public void insertTmprPassword(Map<?,?> map) {
    	insert("LoginUsr.insertTmprPassword", map);
    }

	/**
	 * 임시 비밀번호 발급 내역을 삭제한다.
	 * @param map userSe, id
	 */
    public void deleteTmprPassword(Map<?,?> map) {
    	delete("LoginUsr.deleteTmprPassword", map);
    }

}
