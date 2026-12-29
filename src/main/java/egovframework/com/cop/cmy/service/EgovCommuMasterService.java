package egovframework.com.cop.cmy.service;

import java.util.List;
import java.util.Map;

public interface EgovCommuMasterService {

	Map<String, Object> selectCommuMasterList(CommunityVO cmmntyVO);

	String insertCommuMaster(Community community);

	/**
	 * 커뮤니티를 등록하고 개설자(frstRegisterId)를 그 커뮤니티의 운영자로 등록한다.
	 */
	void insertCommuMasterAndManager(Community community);

	/**
	 * 사용자가 개설한 커뮤니티가 있으면 true. 사용중지(USE_AT='N')된 커뮤니티도 포함한다.
	 */
	boolean existsCommuMasterByRegister(String frstRegisterId);

	CommunityVO selectCommuMaster(CommunityVO cmmntyVO);

	/**
	 * 커뮤니티 정보를 수정한다. 관리자가 사용중지한 커뮤니티이면 EgovAccessDeniedException 을 던진다.
	 */
	void updateCommuMaster(Community community);

	/**
	 * 커뮤니티를 삭제(사용중지)한다. 관리자가 사용중지한 커뮤니티이면 EgovAccessDeniedException 을 던진다.
	 */
	void deleteBBSMasterInf(Community community);

	/**
	 * 커뮤니티의 사용여부를 바꾼다. 개설자도 관리자도 아니거나 없는 커뮤니티이면 EgovAccessDeniedException 을 던진다.
	 * 관리자가 사용중지한 커뮤니티는 개설자가 바꿀 수 없고, 같은 예외를 던진다.
	 *
	 * @param cmmntyId 커뮤니티 ID
	 * @param useAt 사용여부(Y/N)
	 * @param uniqId 로그인한 사용자의 고유 ID
	 * @param admin 관리자이면 true. 개설자가 아니어도 바꿀 수 있다
	 */
	void updateCommuUseAt(String cmmntyId, String useAt, String uniqId, boolean admin);
	
	List<CommunityVO> selectCommuMasterListPortlet(CommunityVO cmmntyVO);
}
