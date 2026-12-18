package egovframework.com.cop.cmy.service.impl;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.cmmn.EgovAbstractServiceImpl;
import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.egovframe.rte.fdl.cmmn.exception.FdlException;
import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.springframework.stereotype.Service;

import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cop.cmy.service.Community;
import egovframework.com.cop.cmy.service.CommunityUserVO;
import egovframework.com.cop.cmy.service.CommunityVO;
import egovframework.com.cop.cmy.service.EgovCommuMasterService;
import jakarta.annotation.Resource;

@Service("EgovCommuMasterService")
public class EgovCommuMasterServiceImpl extends EgovAbstractServiceImpl implements EgovCommuMasterService{

	@Resource(name = "EgovCommuMasterDAO")
    private EgovCommuMasterDAO egovCommuMasterDAO;

	@Resource(name = "EgovCommuManageDAO")
    private EgovCommuManageDAO egovCommuManageDAO;

    @Resource(name = "egovCmmntyIdGnrService")
    private EgovIdGnrService idgenService;

	@Override
	public Map<String, Object> selectCommuMasterList(CommunityVO cmmntyVO) {

		List<CommunityVO> result = egovCommuMasterDAO.selectCommuMasterList(cmmntyVO);
		int cnt = egovCommuMasterDAO.selectCommuMasterListCnt(cmmntyVO);

		Map<String, Object> map = new HashMap<>();

		map.put("resultList", result);
		map.put("resultCnt", Integer.toString(cnt));

		return map;
	}

	@Override
	public String insertCommuMaster(Community community) {
		//게시판 ID 채번
		String cmmntyId;
		try {
			cmmntyId = idgenService.getNextStringId();
		} catch (FdlException e) {
			throw new BaseRuntimeException(e);
		}
		community.setCmmntyId(cmmntyId);

		egovCommuMasterDAO.insertCommuMaster(community);

		return cmmntyId;
	}

	@Override
	public void insertCommuMasterAndManager(Community community) {
		String cmmntyId = insertCommuMaster(community);

		CommunityUserVO manager = new CommunityUserVO();
		manager.setCmmntyId(cmmntyId);
		manager.setEmplyrId(community.getFrstRegisterId());
		manager.setMngrAt("Y");
		manager.setMberSttus("P");
		manager.setUseAt("Y");
		manager.setFrstRegisterId(community.getFrstRegisterId());

		egovCommuManageDAO.insertCommuUserRqst(manager);
	}

	@Override
	public boolean existsCommuMasterByRegister(String frstRegisterId) {
		return egovCommuMasterDAO.selectCommuMasterCntByRegister(frstRegisterId) > 0;
	}

	@Override
	public CommunityVO selectCommuMaster(CommunityVO cmmntyVO) {
		CommunityVO resultVO = egovCommuMasterDAO.selectCommuMasterDetail(cmmntyVO);
        if (resultVO == null) {
			throw new BaseRuntimeException(processException("info.nodata.msg"));
		}
        return resultVO;
	}

	@Override
	public void updateCommuMaster(Community community) {
		assertChanged(egovCommuMasterDAO.updateCommuMaster(community));
	}

	@Override
	public void updateCommuUseAt(String cmmntyId, String useAt, String uniqId, boolean admin) {
		if (!"Y".equals(useAt) && !"N".equals(useAt)) {
			throw new BaseRuntimeException("사용여부는 Y 또는 N 이어야 합니다.");
		}
		if (cmmntyId == null || cmmntyId.isEmpty() || uniqId == null || uniqId.isEmpty()) {
			throw new EgovAccessDeniedException("커뮤니티를 바꿀 권한이 없습니다.");
		}
		Community community = new Community();
		community.setCmmntyId(cmmntyId);
		community.setUseAt(useAt);
		// 관리자는 개설자를 따지지 않는다(매퍼가 null 이면 개설자 조건을 뺀다)
		community.setFrstRegisterId(admin ? null : uniqId);
		community.setLastUpdusrId(uniqId);
		assertChanged(egovCommuMasterDAO.updateCommuUseAt(community));
	}

	/** 매퍼가 권한이 없거나 관리자가 사용중지한 커뮤니티를 제외하므로 바뀐 것이 없으면 거부한다 */
	private static void assertChanged(int count) {
		if (count == 0) {
			throw new EgovAccessDeniedException("커뮤니티를 바꿀 권한이 없거나 관리자가 사용중지한 커뮤니티입니다.");
		}
	}

	@Override
	public void deleteBBSMasterInf(Community community) {
		assertChanged(egovCommuMasterDAO.deleteCommuMaster(community));
	}

	@Override
	public List<CommunityVO> selectCommuMasterListPortlet(CommunityVO cmmntyVO) {
		return egovCommuMasterDAO.selectCommuMasterListPortlet(cmmntyVO);
	}

}
