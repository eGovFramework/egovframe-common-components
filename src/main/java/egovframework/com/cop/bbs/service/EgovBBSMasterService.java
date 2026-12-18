package egovframework.com.cop.bbs.service;

import java.util.List;
import java.util.Map;

import egovframework.com.cmm.LoginVO;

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

public interface EgovBBSMasterService {

	Map<String, Object> selectNotUsedBdMstrList(BoardMasterVO boardMasterVO);

	void deleteBBSMasterInf(BoardMaster boardMaster);

	void updateBBSMasterInf(BoardMaster boardMaster);

	BoardMasterVO selectBBSMasterInf(BoardMasterVO boardMasterVO);

	Map<String, Object> selectBBSMasterInfs(BoardMasterVO boardMasterVO);
	
	void insertBBSMasterInf(BoardMaster boardMaster);

	/*
	 * 블로그 관련
	 */
	Map<String, Object> selectBlogMasterInfs(BoardMasterVO boardMasterVO);
	
	String checkBlogUser(BlogVO blogVO);
	
	BlogVO checkBlogUser2(BlogVO blogVO);

	void insertBoardBlogUserRqst(BlogUser blogUser);
	
	void insertBlogMaster(Blog blog);

  void insertBlogMasterAndBoardBlogUserRqst(Blog blog, LoginVO user);

	BlogVO selectBlogDetail(BlogVO blogVO);

	/** 블로그관리 상세·수정 화면용 조회. 없으면 예외 */
	BlogVO selectBlogMaster(String blogId);

	/** 개설자 본인이 블로그명·소개·사용여부를 바꾼다. blog.frstRegisterId 가 개설자가 아니거나 관리자가 중지한 블로그이면 거부한다 */
	void updateBlogMaster(Blog blog);

	/**
	 * 블로그의 사용여부를 바꾼다. 개설자도 관리자도 아니거나 없는 블로그이면 EgovAccessDeniedException 을 던진다.
	 * 관리자가 사용중지한 블로그는 개설자가 바꿀 수 없고, 같은 예외를 던진다.
	 *
	 * @param blogId 블로그 ID
	 * @param useAt 사용여부(Y/N)
	 * @param uniqId 로그인한 사용자의 고유 ID
	 * @param admin 관리자이면 true. 개설자가 아니어도 바꿀 수 있다
	 */
	void updateBlogUseAt(String blogId, String useAt, String uniqId, boolean admin);

	List<BlogVO> selectBlogListPortlet(BlogVO blogVO);

	List<BoardMasterVO> selectBBSListPortlet(BoardMasterVO boardMasterVO);

}
