package egovframework.com.uss.umt.service;
import java.util.List;

import org.egovframe.rte.psl.dataaccess.util.EgovMap;

/**
 * 사용자관리에 관한 인터페이스클래스를 정의한다.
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
 *   2017.07.21  장동한 			로그인인증제한 작업
 *
 * </pre>
 */
public interface EgovEmplyrManageService  {

	/**
	 * 입력한 사용자아이디의 중복여부를 체크하여 사용가능여부를 확인
	 * @param checkId 중복여부 확인대상 아이디
	 * @return 사용가능여부(아이디 사용회수 int)
	 * @throws Exception
	 */
	public int checkIdDplct(String checkId) throws Exception;

	/**
	 * 화면에 조회된 사용자의 정보를 데이터베이스에서 삭제
	 * @param checkedIdForDel 삭제대상 업무사용자아이디
	 * @throws Exception
	 */
	public void deleteEmplyr(String checkedIdForDel) throws Exception;

	/**
	 * @param userManageVO 업무사용자 등록정보
	 * @return result 등록결과
	 * @throws Exception
	 */
	public String insertEmplyr(EmplyrManageVO emplyrManageVO) throws Exception;

	/**
	 * 기 등록된 사용자 중 검색조건에 맞는 사용자의 정보를 데이터베이스에서 읽어와 화면에 출력
	 * @param emplyrId 상세조회대상 업무사용자 아이디
	 * @return userManageVO 업무사용자 상세정보
	 * @throws Exception
	 */
	public EmplyrManageVO selectEmplyr(String emplyrId) throws Exception;

	/**
	 * 기 등록된 특정 사용자의 정보를 데이터베이스에서 읽어와 화면에 출력
	 * @param userSearchVO 검색조건
	 * @return List<UserManageVO> 업무사용자 목록정보
	 * @throws Exception
	 */
	public List<EgovMap> selectEmplyrList(UserDefaultVO userSearchVO) throws Exception;

	/**
	 * 기 등록된 특정 사용자목록의 전체수를 확인
	 * @param userSearchVO 검색조건
	 * @return 총사용자개수(int)
	 * @throws Exception
	 */
	public int selectEmplyrListTotCnt(UserDefaultVO userSearchVO) throws Exception;

	/**
	 * 화면에 조회된 사용자의 기본정보를 수정하여 항목의 정합성을 체크하고 수정된 데이터를 데이터베이스에 반영
	 * @param userManageVO 업무사용자 수정정보
	 * @throws Exception
	 */
	public void updateEmplyr(EmplyrManageVO emplyrManageVO) throws Exception;

	/**
	 * 사용자정보 수정시 히스토리 정보를 추가
	 * @param userManageVO 업무사용자 수정정보
	 * @return result 등록결과
	 * @throws Exception
	 */
	public String insertEmplyrHistory(EmplyrManageVO emplyrManageVO) throws Exception;

	/**
	 * 업무사용자 암호 수정
	 * @param emplyrPasswordManageVO 업무사용자 비밀번호 수정정보
	 * @throws Exception
	 */
	public void updatePassword(EmplyrPasswordManageVO emplyrPasswordManageVO) throws Exception;

	/**
	 * 사용자가 비밀번호를 기억하지 못할 때 비밀번호를 찾을 수 있도록 함
	 * @param emplyrPasswordManageVO 업무사용자 암호 조회조건정보
	 * @return emplyrPasswordManageVO 업무사용자 암호정보
	 * @throws Exception
	 */
	public EmplyrPasswordManageVO selectPassword(EmplyrPasswordManageVO emplyrPasswordManageVO) throws Exception;
	

	/**
	 * 로그인인증제한 해제 
	 * @param userManageVO 업무사용자 수정정보
	 * @return void
	 * @throws Exception
	 */
	public void updateLockIncorrect(EmplyrManageVO emplyrManageVO) throws Exception;

	/**
	 * KISA 보안취약점 조치(KVE-2026-3649) - 아이디가 일반회원·기업회원·업무사용자 중 어디에서든 쓰이고 있는지 확인한다.
	 * @param userId 확인할 아이디
	 * @return 사용 중이거나 비어 있으면 true
	 */
	public boolean isUserIdInUse(String userId);
}
