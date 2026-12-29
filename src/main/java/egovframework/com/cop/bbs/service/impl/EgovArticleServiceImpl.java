package egovframework.com.cop.bbs.service.impl;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.cmmn.EgovAbstractServiceImpl;
import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.egovframe.rte.fdl.cmmn.exception.FdlException;
import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.exception.EgovClosedBlogException;
import egovframework.com.cmm.exception.EgovClosedCommunityException;
import egovframework.com.cmm.service.EgovFileMngService;
import egovframework.com.cmm.service.EgovFileMngUtil;
import egovframework.com.cmm.service.FileVO;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.bbs.service.Board;
import egovframework.com.cop.bbs.service.BoardMasterVO;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cop.bbs.service.EgovArticleService;
import javax.annotation.Resource;

/**
 * 게시물 관리를 위한 ServiceImpl 클래스
 * 
 * <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2024.10.29  inganyoyo     Transaction 처리 오류 수정(Article)
 *   2025.06.03  이백행          PMD로 소프트웨어 보안약점 진단하고 제거하기-AvoidReassigningParameters(매개변수 재할당 방지), LocalVariableNamingConventions(지역 변수 명명 규칙)
 *
 * </pre>
 */

@Service("EgovArticleService")
public class EgovArticleServiceImpl extends EgovAbstractServiceImpl implements EgovArticleService {

	@Resource(name = "EgovArticleDAO")
	private EgovArticleDAO egovArticleDao;

	@Resource(name = "EgovFileMngService")
	private EgovFileMngService fileService;

	@Resource(name = "propertiesService")
	protected EgovPropertyService propertyService;

	@Resource(name = "egovNttIdGnrService")
	private EgovIdGnrService nttIdgenService;
	@Resource(name = "EgovFileMngUtil")
	private EgovFileMngUtil fileUtil;
	@Resource(name = "EgovFileMngService")
	private EgovFileMngService fileMngService;

	@Override
	public Map<String, Object> selectArticleList(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		setReaderFromLogin(boardVO);

		List<BoardVO> list = egovArticleDao.selectArticleList(boardVO);

		int cnt = egovArticleDao.selectArticleListCnt(boardVO);

		Map<String, Object> map = new HashMap<>();

		map.put("resultList", list);
		map.put("resultCnt", Integer.toString(cnt));

		return map;
	}

	@Override
	public BoardVO selectArticleDetail(BoardVO boardVO) {
		increaseInqireCo(boardVO);

		return egovArticleDao.selectArticleDetail(boardVO);
	}

	@Override
	public BoardVO selectArticleDetailNoCount(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		return egovArticleDao.selectArticleDetail(boardVO);
	}

	@Override
	public void increaseInqireCo(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		int iniqireCo = egovArticleDao.selectMaxInqireCo(boardVO);

		boardVO.setInqireCo(iniqireCo);
		egovArticleDao.updateInqireCo(boardVO);
	}

	@Override
	public BoardVO selectArticleCnOne(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		setReaderFromLogin(boardVO);
		return egovArticleDao.selectArticleCnOne(boardVO);
	}

	@Override
	public List<BoardVO> selectArticleDetailDefault(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		setReaderFromLogin(boardVO);
		return egovArticleDao.selectArticleDetailDefault(boardVO);
	}

	@Override
	public int selectArticleDetailDefaultCnt(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		setReaderFromLogin(boardVO);
		return egovArticleDao.selectArticleDetailDefaultCnt(boardVO);
	}

	@Override
	public List<BoardVO> selectArticleDetailCn(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		return egovArticleDao.selectArticleDetailCn(boardVO);
	}

	@Override
	public void insertArticleAndFiles(Board board, List<MultipartFile> files) {
		assertBoardOpen(board.getBbsId());
		List<FileVO> result = null;
		String atchFileId = "";

		if (files != null && !files.isEmpty()) {
			result = fileUtil.parseFileInf(files, "BBS_", 0, "", "");
			atchFileId = fileMngService.insertFileInfs(result);
		}
		board.setAtchFileId(atchFileId);

		if ("Y".equals(board.getReplyAt())) {
			// 답글인 경우 1. Parnts를 세팅, 2.Parnts의 sortOrdr을 현재글의 sortOrdr로 가져오도록, 3.nttNo는 현재
			// 게시판의 순서대로
			// replyLc는 부모글의 ReplyLc + 1

			try {
				board.setNttId((long) nttIdgenService.getNextIntegerId()); // 답글에 대한 nttId 생성
			} catch (FdlException e) {
				throw new BaseRuntimeException(e);
			}
			egovArticleDao.replyArticle(board);

		} else {
			// 답글이 아닌경우 Parnts = 0, replyLc는 = 0, sortOrdr = nttNo(Query에서 처리)
			board.setParnts("0");
			board.setReplyLc("0");
			board.setReplyAt("N");
			try {
				board.setNttId((long) nttIdgenService.getNextIntegerId());// 2011.09.22
			} catch (FdlException e) {
				throw new BaseRuntimeException(e);
			}

			egovArticleDao.insertArticle(board);
		}
	}

	@Override
	public void updateGuestPassword(Board board) {
		assertBoardOpen(board.getBbsId());
		egovArticleDao.updateGuestPassword(board);
	}

	@Override
	public void updateArticle(Board board) {
		assertBoardOpen(board.getBbsId());
		egovArticleDao.updateArticle(board);
	}

	@Override
	public void updateArticleAndFiles(Board board, List<MultipartFile> files, String atchFileId) {
		assertBoardOpen(board.getBbsId());
		if (files != null && !files.isEmpty()) {
			if (atchFileId == null || "".equals(atchFileId)) {
				List<FileVO> result = fileUtil.parseFileInf(files, "BBS_", 0, "", "");
				board.setAtchFileId(fileMngService.insertFileInfs(result));
			} else {
				FileVO fvo = new FileVO();
				fvo.setAtchFileId(atchFileId);
				int cnt = fileMngService.getMaxFileSN(fvo);
				List<FileVO> fvoList = fileUtil.parseFileInf(files, "BBS_", cnt, atchFileId, "");
				fileMngService.updateFileInfs(fvoList);
			}
		}

		this.updateArticle(board);
	}

	@Override
	public void deleteArticle(Board board) {
		assertBoardOpen(board.getBbsId());
		FileVO fvo = new FileVO();

		fvo.setAtchFileId(board.getAtchFileId());

		board.setNttSj("이 글은 작성자에 의해서 삭제되었습니다.");

		egovArticleDao.deleteArticle(board);

		if (fvo.getAtchFileId() != null && !"".equals(fvo.getAtchFileId())) {
			fileService.deleteAllFileInf(fvo);
		}

	}

	@Override
	public List<BoardVO> selectNoticeArticleList(BoardVO boardVO) {
		assertBoardOpen(boardVO.getBbsId());
		setReaderFromLogin(boardVO);
		return egovArticleDao.selectNoticeArticleList(boardVO);
	}

	@Override
	public List<BoardVO> selectBlogNmList(BoardVO boardVO) {
		// 블로그 메인이 부르는 조회이므로 여기서 막으면 사용중지한 블로그의 메인이 열리지 않는다
		if (egovArticleDao.selectClosedBlogCnt(boardVO.getBlogId()) > 0) {
			throw new EgovClosedBlogException("사용이 중지된 블로그입니다.");
		}
		return egovArticleDao.selectBlogNmList(boardVO);
	}

	@Override
	public Map<String, Object> selectGuestArticleList(BoardVO vo) {
		assertBoardOpen(vo.getBbsId());
		// KISA 보안취약점 조치(KVE-2026-3650) - 조회자는 요청 값이 아닌 로그인 정보로 정한다.
		// 매퍼가 방명록(BBST03) 게시판의 글만, 비밀글은 작성자 본인 것만 돌려준다. 이 메서드를 쓰는 모든 화면(목록·수정·검증 실패)에 적용된다.
		setReaderFromLogin(vo);

		List<BoardVO> list = egovArticleDao.selectGuestArticleList(vo);

		int cnt = egovArticleDao.selectGuestArticleListCnt(vo);

		Map<String, Object> map = new HashMap<>();

		map.put("resultList", list);
		map.put("resultCnt", Integer.toString(cnt));

		return map;
	}

	@Override
	public int selectLoginUser(BoardVO boardVO) {
		return egovArticleDao.selectLoginUser(boardVO);
	}

	@Override
	public Map<String, Object> selectBlogListManager(BoardVO vo) {
		List<BoardMasterVO> result = egovArticleDao.selectBlogListManager(vo);
		int cnt = egovArticleDao.selectBlogListManagerCnt(vo);

		Map<String, Object> map = new HashMap<>();

		map.put("resultList", result);
		map.put("resultCnt", Integer.toString(cnt));

		return map;
	}

	@Override
	public void assertBoardOpen(String bbsId) {
		if (egovArticleDao.selectClosedCommuBoardCnt(bbsId) > 0) {
			throw new EgovClosedCommunityException("사용이 중지된 커뮤니티입니다.");
		}
		if (egovArticleDao.selectClosedBlogBoardCnt(bbsId) > 0) {
			throw new EgovClosedBlogException("사용이 중지된 블로그입니다.");
		}
	}

	/**
	 * 조회자를 요청 값이 아닌 로그인 정보로 정한다. 매퍼가 이 값으로 남의 비밀글을 목록·검색·건수에서 제외한다(KVE-2026-3891).
	 */
	private static void setReaderFromLogin(BoardVO boardVO) {
		Object principal = EgovUserDetailsHelper.getAuthenticatedUser();
		String readerUniqId = principal instanceof LoginVO ? ((LoginVO) principal).getUniqId() : null;
		boardVO.setReaderUniqId(readerUniqId == null ? "" : readerUniqId);
	}
}
