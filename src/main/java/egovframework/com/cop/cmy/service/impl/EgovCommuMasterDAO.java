package egovframework.com.cop.cmy.service.impl;

import java.util.List;

import org.springframework.stereotype.Repository;

import egovframework.com.cmm.service.impl.EgovComAbstractDAO;
import egovframework.com.cop.cmy.service.Community;
import egovframework.com.cop.cmy.service.CommunityVO;

@Repository("EgovCommuMasterDAO")
public class EgovCommuMasterDAO extends EgovComAbstractDAO {

	public List<CommunityVO> selectCommuMasterList(CommunityVO cmmntyVO) {
		return selectList("CommuMaster.selectCommuMasterList", cmmntyVO);
	}

	public int selectCommuMasterListCnt(CommunityVO cmmntyVO) {
		return selectOne("CommuMaster.selectCommuMasterListCnt", cmmntyVO);
	}

	public int insertCommuMaster(Community community) {
		return insert("CommuMaster.insertCommuMaster", community);
	}

	public int selectCommuMasterCntByRegister(String frstRegisterId) {
		return selectOne("CommuMaster.selectCommuMasterCntByRegister", frstRegisterId);
	}

	public CommunityVO selectCommuMasterDetail(CommunityVO cmmntyVO) {
		return selectOne("CommuMaster.selectCommuMasterDetail", cmmntyVO);
	}

	public int updateCommuMaster(Community community) {
		return update("CommuMaster.updateCommuMaster", community);
	}

	/** frstRegisterId 가 개설자인 커뮤니티만 바꾸고(null 이면 관리자용으로 개설자를 따지지 않는다), 바꾼 건수를 돌려준다 */
	public int updateCommuUseAt(Community community) {
		return update("CommuMaster.updateCommuUseAt", community);
	}

	public int deleteCommuMaster(Community community) {
		return update("CommuMaster.deleteCommuMaster", community);
	}

	/**
	 * 포트릿을 위한 커뮤니티 정보 목록 정보를 조회한다.
	 *
	 * @param cmmntyVO
	 * @return
	 */
	public List<CommunityVO> selectCommuMasterListPortlet(CommunityVO cmmntyVO) {
		return selectList("CommuMaster.selectCommuMasterListPortlet", cmmntyVO);
	}

}
