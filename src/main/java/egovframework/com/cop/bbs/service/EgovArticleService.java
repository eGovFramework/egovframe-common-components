package egovframework.com.cop.bbs.service;

import java.util.List;
import java.util.Map;

import org.springframework.web.multipart.MultipartFile;

/**
 * <pre>
 * << 개정이력(Modification Information) >>
 *   
 *   수정일			수정자		수정내용
 *  -------			--------	---------------------------
 *   2024.10.29		inganyoyo	Transaction 처리 오류 수정(Article)
 * </pre>
 */

public interface EgovArticleService {

	Map<String, Object> selectArticleList(BoardVO boardVO);

	BoardVO selectArticleDetail(BoardVO boardVO);

	// 조회수를 올리지 않는 단건 조회 — 권한 확인·수정·삭제용
	BoardVO selectArticleDetailNoCount(BoardVO boardVO);

	void increaseInqireCo(BoardVO boardVO);
	
	void insertArticleAndFiles(Board board, List<MultipartFile> files);

	void updateArticle(Board board);

  void updateArticleAndFiles(Board board, List<MultipartFile> files, String atchFileId);

  void deleteArticle(Board board);

	List<BoardVO> selectNoticeArticleList(BoardVO boardVO);
	
	Map<String, Object> selectGuestArticleList(BoardVO vo);
	
	/*
	 * 블로그 관련
	 */
	BoardVO selectArticleCnOne(BoardVO boardVO);
	
	List<BoardVO> selectBlogNmList(BoardVO boardVO);
	
	Map<String, Object> selectBlogListManager(BoardVO boardVO);
	
	List<BoardVO> selectArticleDetailDefault(BoardVO boardVO);
	
	int selectArticleDetailDefaultCnt(BoardVO boardVO);
	
	List<BoardVO> selectArticleDetailCn(BoardVO boardVO);
	
	int selectLoginUser(BoardVO boardVO);

	/**
	 * 사용이 중지된 커뮤니티의 게시판이면 EgovClosedCommunityException, 블로그의 게시판이면 EgovClosedBlogException 을 던진다.
	 * 이 서비스의 글 조회·등록·수정·삭제는 스스로 확인하므로, 이 서비스를 거치지 않는 화면과 처리에서만 호출한다.
	 */
	void assertBoardOpen(String bbsId);

	/** 방명록 글의 비밀번호만 바꾼다. 작성자 확인과 암호화는 호출하는 쪽에서 마친다. */
	void updateGuestPassword(Board board);
}
