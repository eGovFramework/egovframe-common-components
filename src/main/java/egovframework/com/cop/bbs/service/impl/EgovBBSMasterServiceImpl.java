package egovframework.com.cop.bbs.service.impl;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.apache.commons.lang3.RandomStringUtils;
import org.egovframe.rte.fdl.cmmn.EgovAbstractServiceImpl;
import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.egovframe.rte.fdl.cmmn.exception.FdlException;
import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.springframework.stereotype.Service;

import egovframework.com.cmm.EgovComponentChecker;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cop.bbs.service.Blog;
import egovframework.com.cop.bbs.service.BlogUser;
import egovframework.com.cop.bbs.service.BlogUserVO;
import egovframework.com.cop.bbs.service.BlogVO;
import egovframework.com.cop.bbs.service.BoardMaster;
import egovframework.com.cop.bbs.service.BoardMasterVO;
import egovframework.com.cop.bbs.service.EgovBBSMasterService;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import jakarta.annotation.Resource;

/**
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일			수정자		수정내용
 *  -------			--------	---------------------------
 *   2024.10.29		inganyoyo	Controller는 Transaction 처리를 하지 않아 Controller에서 오류 발생 시 데이터 정합성 오류 문제 발생
 *   2026.07.06		이백행		[2026년 컨트리뷰션] 불필요한 예외 제거
 * </pre>
 */

@Service("EgovBBSMasterService")
public class EgovBBSMasterServiceImpl extends EgovAbstractServiceImpl implements EgovBBSMasterService {

	@Resource(name = "EgovBBSMasterDAO")
    private EgovBBSMasterDAO egovBBSMasterDao;

    @Resource(name = "egovBBSMstrIdGnrService")
    private EgovIdGnrService idgenService;

    //---------------------------------
    // 2009.06.26 : 2단계 기능 추가
    //---------------------------------
    @Resource(name = "BBSAddedOptionsDAO")
    private BBSAddedOptionsDAO addedOptionsDAO;
    ////-------------------------------

  @Resource(name = "egovBlogIdGnrService")
  private EgovIdGnrService idgenServiceBlog;

  @Resource(name = "egovBBSMstrIdGnrService")
  private EgovIdGnrService idgenServiceBbs;

	@Override
	public Map<String, Object> selectNotUsedBdMstrList(BoardMasterVO boardMasterVO) {
		// TODO Auto-generated method stub
		return null;
	}

	@Override
	public void deleteBBSMasterInf(BoardMaster boardMaster) {
		egovBBSMasterDao.deleteBBSMaster(boardMaster);
	}

	@Override
	public void updateBBSMasterInf(BoardMaster boardMaster) {
		egovBBSMasterDao.updateBBSMaster(boardMaster);

		//---------------------------------
		// 2009.06.26 : 2단계 기능 추가
		//---------------------------------
		if (boardMaster.getOption().equals("comment") || boardMaster.getOption().equals("stsfdg")) {
		    addedOptionsDAO.insertAddedOptionsInf(boardMaster);
		}

	}

	@Override
	public BoardMasterVO selectBBSMasterInf(BoardMasterVO boardMasterVO) {
		BoardMasterVO resultVO = egovBBSMasterDao.selectBBSMasterDetail(boardMasterVO);
        if (resultVO == null) {
			throw new BaseRuntimeException(processException("info.nodata.msg"));
		}

    	if(EgovComponentChecker.hasComponent("EgovBBSCommentService") || EgovComponentChecker.hasComponent("EgovBBSSatisfactionService")){//2011.09.15
    	    BoardMasterVO options = addedOptionsDAO.selectAddedOptionsInf(boardMasterVO);

    	    if (options != null) {
	    		if (options.getCommentAt().equals("Y")) {
	    			resultVO.setOption("comment");
	    		}

	    		if (options.getStsfdgAt().equals("Y")) {
	    			resultVO.setOption("stsfdg");
	    		}
    	    } else {
    	    	resultVO.setOption("na");	// 미지정 상태로 수정 가능 (이미 지정된 경우는 수정 불가로 처리)
    	    }
    	}

        return resultVO;
	}

	@Override
	public Map<String, Object> selectBBSMasterInfs(BoardMasterVO boardMasterVO) {
		List<BoardMasterVO> result = egovBBSMasterDao.selectBBSMasterInfs(boardMasterVO);
		int cnt = egovBBSMasterDao.selectBBSMasterInfsCnt(boardMasterVO);

		Map<String, Object> map = new HashMap<>();

		map.put("resultList", result);
		map.put("resultCnt", Integer.toString(cnt));

		return map;
	}

	@Override
	public Map<String, Object> selectBlogMasterInfs(BoardMasterVO boardMasterVO) {
		List<BlogVO> result = egovBBSMasterDao.selectBlogMasterInfs(boardMasterVO);
		int cnt = egovBBSMasterDao.selectBlogMasterInfsCnt(boardMasterVO);

		Map<String, Object> map = new HashMap<>();

		map.put("resultList", result);
		map.put("resultCnt", Integer.toString(cnt));

		return map;
	}

	@Override
	public void insertBBSMasterInf(BoardMaster boardMaster) {

		//2021 github 반영
		//String bbsId = idgenService.getNextStringId();
		//게시판 ID 채번
		String bbsId;
		try {
			bbsId = idgenService.getNextStringId() + RandomStringUtils.randomAlphabetic(10);
		} catch (FdlException e) {
			throw new BaseRuntimeException(e);
		}
		boardMaster.setBbsId(bbsId);

		egovBBSMasterDao.insertBBSMasterInf(boardMaster);

		//---------------------------------
		// 2009.06.26 : 2단계 기능 추가
		//---------------------------------
		if (boardMaster.getOption().equals("comment") || boardMaster.getOption().equals("stsfdg")) {
		    addedOptionsDAO.insertAddedOptionsInf(boardMaster);
		}

	}

	@Override
	public String checkBlogUser(BlogVO blogVO) {

		int userCnt = egovBBSMasterDao.checkExistUser(blogVO);

		if (userCnt == 0) {
		    return "";
		} else {
		    return "EXIST";
		}
	}

	@Override
	public BlogVO checkBlogUser2(BlogVO blogVO) {
		BlogVO userBlog = egovBBSMasterDao.checkExistUser2(blogVO);
		return userBlog;
	}

	@Override
	public void insertBoardBlogUserRqst(BlogUser blogUser) {
		egovBBSMasterDao.insertBoardBlogUserRqst(blogUser);
	}

	@Override
	public void insertBlogMaster(Blog blog) {
		egovBBSMasterDao.insertBlogMaster(blog);
	}

  @Override
  public void insertBlogMasterAndBoardBlogUserRqst(Blog blog, LoginVO user) {

    String blogId;
    String bbsId;
	try {
		blogId = idgenServiceBlog.getNextStringId(); //블로그 아이디 채번
		bbsId = idgenServiceBbs.getNextStringId(); //게시판 아이디 채번
	} catch (FdlException e) {
		throw new BaseRuntimeException(e);
	}

    blog.setRegistSeCode("REGC02");
    blog.setFrstRegisterId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
    blog.setBbsId(bbsId);
    blog.setBlogId(blogId);
    blog.setBlogAt("Y");

    // 블로그 개설자의 정보를 등록한다.
    // 2022.11.11 시큐어코딩 처리
    BlogUserVO blogUserVO = new BlogUserVO();
    blogUserVO.setBlogId(blogId);
    blogUserVO.setEmplyrId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
    blogUserVO.setMngrAt("Y");
    blogUserVO.setMberSttus("P");
    blogUserVO.setUseAt("Y");
    blogUserVO.setFrstRegisterId(
        user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
    // 블로그 정보와 개설자 정보 등록한다
    // Controller는 Transaction처리를 하지 않아 Controller에서 오류 발생 시 데이터 정합성 오류 문제 발생

    this.insertBlogMaster(blog);
    this.insertBoardBlogUserRqst(blogUserVO);
  }

	@Override
	public BlogVO selectBlogDetail(BlogVO blogVO) {
		BlogVO resultVO = egovBBSMasterDao.selectBlogDetail(blogVO);
        if (resultVO == null) {
			throw new BaseRuntimeException(processException("info.nodata.msg"));
		}
        return resultVO;
	}

	@Override
	public BlogVO selectBlogMaster(String blogId) {
		BlogVO blogVO = new BlogVO();
		blogVO.setBlogId(blogId);
		BlogVO resultVO = EgovStringUtil.isNullToString(blogId).isEmpty() ? null : egovBBSMasterDao.selectBlogMaster(blogVO);
		if (resultVO == null) {
			throw new EgovAccessDeniedException("블로그를 찾을 수 없습니다.");
		}
		return resultVO;
	}

	@Override
	public void updateBlogMaster(Blog blog) {
		if (!"Y".equals(blog.getUseAt()) && !"N".equals(blog.getUseAt())) {
			throw new BaseRuntimeException("사용여부는 Y 또는 N 이어야 합니다.");
		}
		if (EgovStringUtil.isNullToString(blog.getBlogId()).isEmpty() || EgovStringUtil.isNullToString(blog.getFrstRegisterId()).isEmpty()) {
			throw new EgovAccessDeniedException("블로그 개설자만 수정할 수 있습니다.");
		}
		// 개설자가 아니거나 관리자가 사용중지한 블로그이면 0건이다
		if (egovBBSMasterDao.updateBlogMaster(blog) == 0) {
			throw new EgovAccessDeniedException("블로그 개설자가 아니거나 관리자가 사용중지한 블로그입니다.");
		}
	}

	@Override
	public void updateBlogUseAt(String blogId, String useAt, String uniqId, boolean admin) {
		if (!"Y".equals(useAt) && !"N".equals(useAt)) {
			throw new BaseRuntimeException("사용여부는 Y 또는 N 이어야 합니다.");
		}
		if (EgovStringUtil.isNullToString(blogId).isEmpty() || EgovStringUtil.isNullToString(uniqId).isEmpty()) {
			throw new EgovAccessDeniedException("블로그 개설자와 관리자만 사용여부를 바꿀 수 있습니다.");
		}
		Blog blog = new Blog();
		blog.setBlogId(blogId);
		blog.setUseAt(useAt);
		// 관리자는 개설자를 따지지 않는다(매퍼가 null 이면 개설자 조건을 뺀다)
		blog.setFrstRegisterId(admin ? null : uniqId);
		blog.setLastUpdusrId(uniqId);
		// 개설자가 아니거나 관리자가 사용중지한 블로그이면 0건이다
		if (egovBBSMasterDao.updateBlogUseAt(blog) == 0) {
			throw new EgovAccessDeniedException("블로그 개설자와 관리자만 사용여부를 바꿀 수 있습니다.");
		}
	}

	@Override
	public List<BlogVO> selectBlogListPortlet(BlogVO blogVO) {
		return egovBBSMasterDao.selectBlogListPortlet(blogVO);
	}

	@Override
	public List<BoardMasterVO> selectBBSListPortlet(BoardMasterVO boardMasterVO) {
		return egovBBSMasterDao.selectBBSListPortlet(boardMasterVO);
	}

}
