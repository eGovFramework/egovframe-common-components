package egovframework.com.uss.umt.service.impl;

import java.util.List;

import org.egovframe.rte.fdl.cmmn.EgovAbstractServiceImpl;
import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.springframework.stereotype.Service;

import egovframework.com.uss.umt.service.EgovEntrprsManageService;
import egovframework.com.uss.umt.service.EgovUserIdDuplicateException;
import egovframework.com.uss.umt.service.EntrprsManageVO;
import egovframework.com.uss.umt.service.EntrprsPasswordManageVO;
import egovframework.com.uss.umt.service.StplatVO;
import egovframework.com.uss.umt.service.UserDefaultVO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import egovframework.com.utl.sim.service.EgovFileScrty;
import javax.annotation.Resource;

/**
 * 기업회원관리에 관한 비즈니스클래스를 정의한다.
 * @author 공통서비스 개발팀 조재영
 * @since 2009.04.10
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.04.10  조재영          최초 생성
 *   2014.12.08	 이기하			암호화방식 변경(EgovFileScrty.encryptPassword)
 *   2017.07.21  장동한 			로그인인증제한 작업
 *
 * </pre>
 */
@Service("entrprsManageService")
public class EgovEntrprsManageServiceImpl extends EgovAbstractServiceImpl implements EgovEntrprsManageService {

	/** emplyrManageDAO */
    @Resource(name="emplyrManageDAO")
    private EmplyrManageDAO emplyrManageDAO;

    /** mberManageDAO */
    @Resource(name="mberManageDAO")
    private MberManageDAO mberManageDAO;

    /** entrprsManageDAO */
    @Resource(name="entrprsManageDAO")
    private EntrprsManageDAO entrprsManageDAO;

    /** egovUsrCnfrmIdGnrService */
    @Resource(name="egovUsrCnfrmIdGnrService")
    private EgovIdGnrService idgenService;

    /**
	 * 기업회원의 기본정보를 화면에서 입력하여 항목의 정합성을 체크하고 데이터베이스에 저장
	 * @param entrprsManageVO 기업회원등록정보
	 * @return result 등록결과
	 * @throws Exception
	 */
    @Override
	public String insertEntrprsmber(EntrprsManageVO entrprsManageVO) throws Exception  {
    	// KISA 보안취약점 조치(KVE-2026-3649) - 화면의 중복확인과 별개로, 등록 직전에 세 유형 전체에서 아이디 중복을 확인한다.
    	if (isUserIdInUse(entrprsManageVO.getEntrprsmberId())) {
    		throw new EgovUserIdDuplicateException("이미 사용 중인 아이디입니다.");
    	}

        //고유아이디 셋팅
    	String uniqId = idgenService.getNextStringId();
        entrprsManageVO.setUniqId(uniqId);
        //패스워드 암호화
		String pass = EgovFileScrty.encryptPassword(entrprsManageVO.getEntrprsMberPassword(), EgovStringUtil.isNullToString(entrprsManageVO.getEntrprsmberId()));//KISA 보안약점 조치 (2018-10-29, 윤창원)
		entrprsManageVO.setEntrprsMberPassword(pass);

        String result = entrprsManageDAO.insertEntrprsmber(entrprsManageVO);
        return result;
    }

    /**
	 * 기 등록된 사용자 중 검색조건에 맞는기업회원의 정보를 데이터베이스에서 읽어와 화면에 출력
	 * @param uniqId 조회대상 기업회원아이디
	 * @return entrprsManageVO 기업회원정보
	 * @throws Exception
	 */
    @Override
	public EntrprsManageVO selectEntrprsmber(String uniqId) {
        EntrprsManageVO entrprsManageVO = entrprsManageDAO.selectEntrprsmber(uniqId);
        return entrprsManageVO;
    }

	/**
	 * 화면에 조회된 기업회원의 기본정보를 수정하여 항목의 정합성을 체크하고 수정된 데이터를 데이터베이스에 반영
	 * @param entrprsManageVO 기업회원수정정보
	 * @throws Exception
	 */
    @Override
	public void updateEntrprsmber(EntrprsManageVO entrprsManageVO) throws Exception {
		// KISA 보안취약점 조치(KVE-2026-3789) - 회원정보 수정으로는 아이디를 바꿀 수 없다. 아이디는 항상 기존 저장값으로 유지한다.
		EntrprsManageVO current = entrprsManageDAO.selectEntrprsmber(entrprsManageVO.getUniqId());
		if (current != null) {
			entrprsManageVO.setEntrprsmberId(current.getEntrprsmberId());
		}

    	//패스워드 암호화
		String pass = EgovFileScrty.encryptPassword(entrprsManageVO.getEntrprsMberPassword(), EgovStringUtil.isNullToString(entrprsManageVO.getEntrprsmberId()));//KISA 보안약점 조치 (2018-10-29, 윤창원)
		entrprsManageVO.setEntrprsMberPassword(pass);
		entrprsManageDAO.updateEntrprsmber(entrprsManageVO);
    }

	/**
	 * 화면에 조회된 기업회원의 정보를 데이터베이스에서 삭제
	 * @param checkedIdForDel 삭제대상기업회원아이디
	 * @throws Exception
	 */
    @Override
	public void deleteEntrprsmber(String checkedIdForDel)  {
        //log.debug("jjyser_delete-->"+checkedIdForDel);
        String [] delId = checkedIdForDel.split(",");
        for (String element : delId) {
            String [] id = element.split(":");
            //log.debug("id[0]:"+id[0]);
            if (id[0].equals("USR03")){
                //업무사용자(직원)삭제
            	emplyrManageDAO.deleteEmplyr(id[1]);
            	emplyrManageDAO.deleteAuthor(id[1]); // 권한 행도 함께 삭제
            }else if(id[0].equals("USR01")){
                //일반회원삭제
                mberManageDAO.deleteMber(id[1]);
                emplyrManageDAO.deleteAuthor(id[1]); // 권한 행도 함께 삭제
            }else if(id[0].equals("USR02")){
                //기업회원삭제
                entrprsManageDAO.deleteEntrprsmber(id[1]);
                emplyrManageDAO.deleteAuthor(id[1]); // 권한 행도 함께 삭제
            }
        }
    }

	/**
	 * 기업회원용 약관정보 조회
	 * @param stplatId 기업회원약관아이디
	 * @return stplatList 기업회원약관정보
	 * @throws Exception
	 */
    @Override
	public List<StplatVO> selectStplat(String stplatId) {
    	List<StplatVO> stplatList = entrprsManageDAO.selectStplat(stplatId);
        return stplatList;
    }

	/**
	 * 기업회원 암호 수정
	 * @param passVO 기업회원수정정보(비밀번호)
	 * @throws Exception
	 */
	@Override
	public void updatePassword(EntrprsPasswordManageVO passVO) throws Exception {
		String newPassword = EgovFileScrty.encryptPassword(passVO.getPassword(), passVO.getEntrprsmberId());
		passVO.setPassword(newPassword);
		passVO.setEntrprsMberPassword(newPassword);
		entrprsManageDAO.updatePassword(passVO);
	}

	/**
	 * 기업회원이 비밀번호를 기억하지 못할 때 비밀번호를 찾을 수 있도록 함
	 * @param passVO 기업회원암호 조회조건정보
	 * @return entrprsManageVO 기업회원암호정보
	 * @throws Exception
	 */
	@Override
	public EntrprsPasswordManageVO selectPassword(EntrprsPasswordManageVO passVO) {
		EntrprsPasswordManageVO entrprsPasswordManageVO = entrprsManageDAO.selectPassword(passVO);
		return entrprsPasswordManageVO;
	}

	/**
	 * 기 등록된기업 회원 중 검색조건에 맞는 회원들의 정보를 데이터베이스에서 읽어와 화면에 출력
	 * @param userSearchVO 검색조건
	 * @return List<EntrprsManageVO> 기업회원목록정보
	 * @throws Exception
	 */
	@Override
	public List<EntrprsManageVO> selectEntrprsMberList(UserDefaultVO userSearchVO) {
		return entrprsManageDAO.selectEntrprsMberList(userSearchVO);
	}

    /**
     * 기업회원 총 개수를 조회한다.
     * @param userSearchVO 검색조건
     * @return 사용자 총 개수(int)
     * @throws Exception
     */
    @Override
	public int selectEntrprsMberListTotCnt(UserDefaultVO userSearchVO) {
    	return entrprsManageDAO.selectEntrprsMberListTotCnt(userSearchVO);
    }

    /**
     * 로그인인증제한 해제
     * @param entrprsManageVO 기업회원정보
     * @return void
     * @throws Exception
     */
    @Override
    public void updateLockIncorrect(EntrprsManageVO entrprsManageVO) throws Exception {
    	entrprsManageDAO.updateLockIncorrect(entrprsManageVO);
    }

	/**
	 * KISA 보안취약점 조치(KVE-2026-3649) - 아이디가 일반회원·기업회원·업무사용자 중 어디에서든 쓰이고 있는지 확인한다.
	 * 비어 있는 아이디는 등록할 수 없으므로 사용 중으로 본다.
	 */
	@Override
	public boolean isUserIdInUse(String userId) {
		if (userId == null || userId.trim().isEmpty()) {
			return true;
		}
		return emplyrManageDAO.checkIdDplct(userId.trim()) > 0;
	}
}
