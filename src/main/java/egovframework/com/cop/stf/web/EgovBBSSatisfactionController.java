package egovframework.com.cop.stf.web;

import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.context.request.RequestAttributes;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.beans.factory.annotation.Autowired;
import org.springmodules.validation.commons.DefaultBeanValidator;

import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cop.bbs.service.EgovArticleService;
import egovframework.com.cop.bbs.service.BoardVO;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.bbs.service.EgovBBSSatisfactionService;
import egovframework.com.cop.bbs.service.Satisfaction;
import egovframework.com.cop.bbs.service.SatisfactionVO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import egovframework.com.utl.sim.service.EgovFileScrty;
import javax.annotation.Resource;

/**
 * 만족도 서비스 컨트롤러 클래스
 * @author 공통컴포넌트개발팀 한성곤
 * @since 2009.06.29
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.06.29  한성곤          최초 생성
 *
 * Copyright (C) 2009 by MOPAS  All right reserved.
 * </pre>
 */
@Controller
public class EgovBBSSatisfactionController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

    /** 필수값 누락으로 글 상세에 돌아갈 때 입력한 값을 남기라는 요청 속성 이름 */
    private static final String KEEP_INPUT = "stsfdgKeepInput";

	@Resource(name="EgovBBSSatisfactionService")
    protected EgovBBSSatisfactionService bbsSatisfactionService;

    @Resource(name = "EgovArticleService")
    private EgovArticleService egovArticleService;

    @Resource(name="propertiesService")
    protected EgovPropertyService propertyService;

    @Resource(name="egovMessageSource")
    EgovMessageSource egovMessageSource;

    //Logger log = Logger.getLogger(this.getClass());

    /**
     * 만족도조사 목록 조회를 제공한다.
     *
     * @param boardVO
     * @param model
     * @return
     */
    @RequestMapping("/cop/stf/selectSatisfactionList.do")
    public String selectSatisfactionList(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, ModelMap model) {

	// 필수값 누락으로 돌아온 요청이면 입력한 값을 지우지 않는다
	boolean keepInput = isKeepInput();

	// 수정 처리된 후 만족도조사 등록 화면으로 처리되기 위한 구현
	if (satisfactionVO.isModified() && !keepInput) {
	    satisfactionVO.setStsfdgNo("");
	    satisfactionVO.setStsfdgCn("");
	    satisfactionVO.setStsfdg(0);
	}

	// 수정을 위한 처리
	if (!satisfactionVO.getStsfdgNo().equals("")) {
	    return "forward:/cop/stf/selectSingleSatisfaction.do";
	}

	//------------------------------------------
	// JSP의 <head> 부분 처리 (javascript 생성)
	//------------------------------------------
	model.addAttribute("type", satisfactionVO.getType());	// head or body

	if (satisfactionVO.getType().equals("head")) {
	    return "egovframework/com/cop/stf/EgovSatisfactionList";
	}
	////----------------------------------------

	LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

	// 부모 글이 비밀글이면 작성자만 — 게시글 상세와 같은 검사. 조회수는 올리지 않는다
	BoardVO parent = new BoardVO();
	parent.setBbsId(satisfactionVO.getBbsId());
	parent.setNttId(satisfactionVO.getNttId());
	parent = egovArticleService.selectArticleDetailNoCount(parent);
	// KISA 보안취약점 조치(KVE-2026-3650 유사) - 부모 글이 없으면(삭제된 글 포함) 거부한다.
	if (parent == null) {
		throw new EgovAccessDeniedException("권한이 없습니다.");
	}
	EgovAuthorizationHelper.assertArticleReadable(parent.getSecretAt(), parent.getFrstRegisterId());

	model.addAttribute("sessionUniqId", user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));

	if (!keepInput || EgovStringUtil.isNullToString(satisfactionVO.getWrterNm()).trim().isEmpty()) {
	    satisfactionVO.setWrterNm(user == null ? "" : EgovStringUtil.isNullToString(user.getName()));
	}

	satisfactionVO.setSubPageUnit(propertyService.getInt("pageUnit"));
	satisfactionVO.setSubPageSize(propertyService.getInt("pageSize"));

	PaginationInfo paginationInfo = new PaginationInfo();
	paginationInfo.setCurrentPageNo(satisfactionVO.getSubPageIndex());
	paginationInfo.setRecordCountPerPage(satisfactionVO.getSubPageUnit());
	paginationInfo.setPageSize(satisfactionVO.getSubPageSize());

	satisfactionVO.setSubFirstIndex(paginationInfo.getFirstRecordIndex());
	satisfactionVO.setSubLastIndex(paginationInfo.getLastRecordIndex());
	satisfactionVO.setSubRecordCountPerPage(paginationInfo.getRecordCountPerPage());

	Map<String, Object> map = bbsSatisfactionService.selectSatisfactionList(satisfactionVO);
	int totCnt = Integer.parseInt((String)map.get("resultCnt"));

	paginationInfo.setTotalRecordCount(totCnt);

	model.addAttribute("resultList", map.get("resultList"));
	model.addAttribute("resultCnt", map.get("resultCnt"));
	model.addAttribute("summary", map.get("summary"));
	model.addAttribute("paginationInfo", paginationInfo);

	if (!keepInput) {
	    satisfactionVO.setStsfdgCn("");	// 등록 후 만족도 내용 처리
	    satisfactionVO.setStsfdg(0);	// 등록 후 만족도 처리
	} else {
	    satisfactionVO.setWrterNm(restoreTyped(satisfactionVO.getWrterNm()));
	    satisfactionVO.setStsfdgCn(restoreTyped(satisfactionVO.getStsfdgCn()));
	}

	return "egovframework/com/cop/stf/EgovSatisfactionList";
    }

    /**
     * 익명용 만족도조사 목록 조회를 제공한다.
     *
     * @param boardVO
     * @param model
     * @return
     *
     * @deprecated 이 경로를 부르는 화면이 없다. 익명 게시판 기능이 빠지면서 이동 대상(/cop/bbs/anonymous/*)도 없어져 동작하지 않는다. 삭제 예정.
     */
    @Deprecated
    @RequestMapping("/cop/stf/anonymous/selectSatisfactionList.do")
    public String selectAnonymousSatisfactionList(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, ModelMap model) {

	// 수정 처리된 후 만족도조사 등록 화면으로 처리되기 위한 구현
	if (satisfactionVO.isModified()) {
	    satisfactionVO.setStsfdgNo("");
	    satisfactionVO.setStsfdgCn("");
	    satisfactionVO.setStsfdg(0);
	    satisfactionVO.setWrterNm("");
	}

	// 수정을 위한 처리
	if (!"".equals(satisfactionVO.getStsfdgNo())) {
	    return "forward:/cop/stf/anonymous/selectSingleSatisfaction.do";
	}

	//------------------------------------------
	// JSP의 <head> 부분 처리 (javascript 생성)
	//------------------------------------------
	model.addAttribute("type", satisfactionVO.getType());	// head or body

	if ("head".equals(satisfactionVO.getType())) {
	    return "egovframework/com/cop/stf/EgovSatisfactionList";
	}
	////----------------------------------------

	// 부모 글이 비밀글이면 작성자만 — 게시글 상세와 같은 기준(익명 경로도 같다)
	BoardVO parent = new BoardVO();
	parent.setBbsId(satisfactionVO.getBbsId());
	parent.setNttId(satisfactionVO.getNttId());
	parent = egovArticleService.selectArticleDetailNoCount(parent);
	// KISA 보안취약점 조치(KVE-2026-3650 유사) - 부모 글이 없으면(삭제된 글 포함) 거부한다.
	if (parent == null) {
		throw new EgovAccessDeniedException("권한이 없습니다.");
	}
	EgovAuthorizationHelper.assertArticleReadable(parent.getSecretAt(), parent.getFrstRegisterId());

	model.addAttribute("anonymous", "true");

	satisfactionVO.setSubPageUnit(propertyService.getInt("pageUnit"));
	satisfactionVO.setSubPageSize(propertyService.getInt("pageSize"));

	PaginationInfo paginationInfo = new PaginationInfo();
	paginationInfo.setCurrentPageNo(satisfactionVO.getSubPageIndex());
	paginationInfo.setRecordCountPerPage(satisfactionVO.getSubPageUnit());
	paginationInfo.setPageSize(satisfactionVO.getSubPageSize());

	satisfactionVO.setSubFirstIndex(paginationInfo.getFirstRecordIndex());
	satisfactionVO.setSubLastIndex(paginationInfo.getLastRecordIndex());
	satisfactionVO.setSubRecordCountPerPage(paginationInfo.getRecordCountPerPage());

	Map<String, Object> map = bbsSatisfactionService.selectSatisfactionList(satisfactionVO);
	int totCnt = Integer.parseInt((String)map.get("resultCnt"));

	paginationInfo.setTotalRecordCount(totCnt);

	model.addAttribute("resultList", map.get("resultList"));
	model.addAttribute("resultCnt", map.get("resultCnt"));
	model.addAttribute("summary", map.get("summary"));
	model.addAttribute("paginationInfo", paginationInfo);

	satisfactionVO.setWrterNm("");
	satisfactionVO.setStsfdgCn("");	// 등록 후 만족도 내용 처리
	satisfactionVO.setStsfdg(0);	// 등록 후 만족도 처리

	return "egovframework/com/cop/stf/EgovSatisfactionList";
    }

    /**
     * 만족도조사를 등록한다.
     *
     * @param satisfactionVO
     * @param satisfaction
     * @param bindingResult
     * @param model
     * @return
     */
    @PostMapping("/cop/stf/insertSatisfaction.do")
    public String insertSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, @ModelAttribute("satisfaction") Satisfaction satisfaction,
	    BindingResult bindingResult, ModelMap model) {
		beanValidator.validate(satisfaction, bindingResult);

		LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

		if (bindingResult.hasErrors() || !isStsfdgSelected(satisfaction)) {
		    // 만족도 목록 화면이 subMsg 를 알림으로 보여 준다
		    model.addAttribute("subMsg", egovMessageSource.getMessage("comCopCmt.articleSatisfactionVO.validate.required"));
		    // 돌아간 화면에 입력한 값을 남긴다
		    model.addAttribute(KEEP_INPUT, Boolean.TRUE);

		    return "forward:/cop/bbs/selectArticleDetail.do";
		}

		if (isAuthenticated) {
		    // 부모 글이 비밀글이면 작성자만 — 게시글 상세와 같은 검사. 조회수는 올리지 않는다
		    BoardVO parent = new BoardVO();
		    parent.setBbsId(satisfaction.getBbsId());
		    parent.setNttId(satisfaction.getNttId());
		    parent = egovArticleService.selectArticleDetailNoCount(parent);
		    // KISA 보안취약점 조치(KVE-2026-3650 유사) - 부모 글이 없으면(삭제된 글 포함) 거부한다.
		    if (parent == null) {
		    	throw new EgovAccessDeniedException("권한이 없습니다.");
		    }
		    EgovAuthorizationHelper.assertArticleReadable(parent.getSecretAt(), parent.getFrstRegisterId());
		    satisfaction.setFrstRegisterId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
		    satisfaction.setWrterId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));

		    satisfaction.setStsfdgPassword("");	// dummy

		    bbsSatisfactionService.insertSatisfaction(satisfaction);

		    satisfactionVO.setStsfdgCn("");
		    satisfactionVO.setStsfdgNo("");
		    satisfactionVO.setStsfdg(0);
		}

		return "forward:/cop/bbs/selectArticleDetail.do";
    }

    /**
     * 익명 만족도조사를 등록한다.
     *
     * @param satisfactionVO
     * @param satisfaction
     * @param bindingResult
     * @param model
     * @return
     *
     * @deprecated 이 경로를 부르는 화면이 없다. 익명 게시판 기능이 빠지면서 이동 대상(/cop/bbs/anonymous/*)도 없어져 동작하지 않는다. 삭제 예정.
     */
    @Deprecated
    @PostMapping("/cop/stf/anonymous/insertSatisfaction.do")
    public String insertAnonymousSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, @ModelAttribute("satisfaction") Satisfaction satisfaction,
	    BindingResult bindingResult, ModelMap model) {
		beanValidator.validate(satisfaction, bindingResult);

		if (bindingResult.hasErrors()) {
		    model.addAttribute("msg", "작성자 및 만족도는 필수 입력값입니다.");

		    return "forward:/cop/stf/anonymous/selectBoardArticle.do";
		}

		// 부모 글이 비밀글이면 작성자만 — 게시글 상세와 같은 기준(익명 경로도 같다)
		BoardVO parent = new BoardVO();
		parent.setBbsId(satisfaction.getBbsId());
		parent.setNttId(satisfaction.getNttId());
		parent = egovArticleService.selectArticleDetailNoCount(parent);
		// KISA 보안취약점 조치(KVE-2026-3650 유사) - 부모 글이 없으면(삭제된 글 포함) 거부한다.
		if (parent == null) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}
		EgovAuthorizationHelper.assertArticleReadable(parent.getSecretAt(), parent.getFrstRegisterId());
		satisfaction.setFrstRegisterId("ANONYMOUS");
		satisfaction.setWrterId("");
		satisfaction.setStsfdgPassword(EgovFileScrty.encryptPassword(satisfaction.getStsfdgPassword(), satisfaction.getStsfdgNo()));

		bbsSatisfactionService.insertSatisfaction(satisfaction);

		satisfactionVO.setStsfdgNo("");
		satisfactionVO.setStsfdgCn("");
		satisfactionVO.setStsfdg(0);
		satisfactionVO.setWrterNm("");

		return "forward:/cop/bbs/anonymous/selectArticleDetail.do";
    }

    /**
     * 만족도조사를 삭제한다.
     *
     * @param satisfactionVO
     * @param satisfaction
     * @param model
     * @return
     */
    @PostMapping("/cop/stf/deleteSatisfaction.do")
    public String deleteSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, @ModelAttribute("satisfaction") Satisfaction satisfaction, ModelMap model) {
	LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
	Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

	if (isAuthenticated) {
	    // 작성자 본인만 삭제 가능하도록 소유권 검증 (회원 만족도조사는 로그인 사용자 명의로만 등록됨)
	    Satisfaction stored = bbsSatisfactionService.selectSatisfaction(satisfactionVO);
	    String loginUniqId = (user == null || user.getUniqId() == null) ? "" : user.getUniqId();
	    if (stored == null || stored.getFrstRegisterId() == null
		    || !stored.getFrstRegisterId().equals(loginUniqId)) {
		model.addAttribute("subMsg", egovMessageSource.getMessage("errors.xss.checkerUser"));
		return "forward:/cop/bbs/selectArticleDetail.do";
	    }

	    egovArticleService.assertBoardOpen(stored.getBbsId());
	    bbsSatisfactionService.deleteSatisfaction(satisfactionVO);
	}

	satisfactionVO.setStsfdgCn("");
	satisfactionVO.setStsfdgNo("");
	satisfactionVO.setStsfdg(0);

	return "forward:/cop/bbs/selectArticleDetail.do";
    }

    /**
     * 익명 만족도조사를 삭제한다.
     *
     * @param satisfactionVO
     * @param satisfaction
     * @param model
     * @return
     *
     * @deprecated 이 경로를 부르는 화면이 없다. 익명 게시판 기능이 빠지면서 이동 대상(/cop/bbs/anonymous/*)도 없어져 동작하지 않는다. 삭제 예정.
     */
    @Deprecated
    @PostMapping("/cop/stf/anonymous/deleteSatisfaction.do")
    public String deleteAnonymousSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, @ModelAttribute("satisfaction") Satisfaction satisfaction, ModelMap model) {

	//-------------------------------
	// 패스워드 비교
	//-------------------------------
	String dbpassword = bbsSatisfactionService.getSatisfactionPassword(satisfactionVO);
	String enpassword = EgovFileScrty.encryptPassword(satisfactionVO.getConfirmPassword(), satisfaction.getStsfdgNo());

	if (!dbpassword.equals(enpassword)) {

	    model.addAttribute("subMsg", egovMessageSource.getMessage("cop.password.not.same.msg"));

	    return "forward:/cop/bbs/anonymous/selectArticleDetail.do";
	}
	////-----------------------------

	egovArticleService.assertBoardOpen(bbsSatisfactionService.selectSatisfaction(satisfactionVO).getBbsId());
	bbsSatisfactionService.deleteSatisfaction(satisfactionVO);

	satisfactionVO.setStsfdgNo("");
	satisfactionVO.setStsfdgCn("");
	satisfactionVO.setStsfdg(0);
	satisfactionVO.setWrterNm("");

	return "forward:/cop/bbs/anonymous/selectBoardArticle.do";
    }

    /**
     * 만족도조사 수정 페이지로 이동한다.
     *
     * @param satisfactionVO
     * @param model
     * @return
     */
    @RequestMapping("/cop/stf/selectSingleSatisfaction.do")
    public String selectSingleSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, ModelMap model) {

	//------------------------------------------
	// JSP의 <head> 부분 처리 (javascript 생성)
	//------------------------------------------
	model.addAttribute("type", satisfactionVO.getType());	// head or body

	if ("head".equals(satisfactionVO.getType())) {
	    return "egovframework/com/cop/stf/EgovSatisfactionList";
	}
	////----------------------------------------

	LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

	// 필수값 누락으로 돌아온 요청이면 저장된 값 대신 입력한 값을 보여 준다
	boolean keepInput = isKeepInput();
	if (!keepInput || EgovStringUtil.isNullToString(satisfactionVO.getWrterNm()).trim().isEmpty()) {
	    satisfactionVO.setWrterNm(user == null ? "" : EgovStringUtil.isNullToString(user.getName()));
	}

	satisfactionVO.setSubPageUnit(propertyService.getInt("pageUnit"));
	satisfactionVO.setSubPageSize(propertyService.getInt("pageSize"));

	PaginationInfo paginationInfo = new PaginationInfo();
	paginationInfo.setCurrentPageNo(satisfactionVO.getSubPageIndex());
	paginationInfo.setRecordCountPerPage(satisfactionVO.getSubPageUnit());
	paginationInfo.setPageSize(satisfactionVO.getSubPageSize());

	satisfactionVO.setSubFirstIndex(paginationInfo.getFirstRecordIndex());
	satisfactionVO.setSubLastIndex(paginationInfo.getLastRecordIndex());
	satisfactionVO.setSubRecordCountPerPage(paginationInfo.getRecordCountPerPage());

	// KISA 보안취약점 조치(KVE-2026-3650 유사) - 목록 조회와 같이 부모 글을 먼저 확인한다.
	// stsfdgNo 를 실어 보내 이 경로로 넘어오면 비밀글의 만족도 목록을 볼 수 있었다.
	BoardVO singleParent = new BoardVO();
	singleParent.setBbsId(satisfactionVO.getBbsId());
	singleParent.setNttId(satisfactionVO.getNttId());
	singleParent = egovArticleService.selectArticleDetailNoCount(singleParent);
	if (singleParent == null) {
		throw new EgovAccessDeniedException("권한이 없습니다.");
	}
	EgovAuthorizationHelper.assertArticleReadable(singleParent.getSecretAt(), singleParent.getFrstRegisterId());

	Map<String, Object> map = bbsSatisfactionService.selectSatisfactionList(satisfactionVO);
	int totCnt = Integer.parseInt((String)map.get("resultCnt"));

	paginationInfo.setTotalRecordCount(totCnt);

	model.addAttribute("resultList", map.get("resultList"));
	model.addAttribute("resultCnt", map.get("resultCnt"));
	model.addAttribute("summary", map.get("summary"));
	model.addAttribute("paginationInfo", paginationInfo);

	Satisfaction data = bbsSatisfactionService.selectSatisfaction(satisfactionVO);

	// 작성자 본인만 상세정보를 볼 수 있도록 소유권 검증 (수정·삭제와 동일)
	String loginUniqId = (user == null || user.getUniqId() == null) ? "" : user.getUniqId();
	if (data == null || data.getFrstRegisterId() == null || !data.getFrstRegisterId().equals(loginUniqId)) {
	    model.addAttribute("subMsg", egovMessageSource.getMessage("errors.xss.checkerUser"));
	    return "egovframework/com/cop/stf/EgovSatisfactionList";
	}

	satisfactionVO.setStsfdgNo(data.getStsfdgNo());
	satisfactionVO.setNttId(data.getNttId());
	satisfactionVO.setBbsId(data.getBbsId());
	satisfactionVO.setWrterId(data.getWrterId());
	satisfactionVO.setStsfdgPassword(null);
	if (!keepInput) {
	    satisfactionVO.setWrterNm(data.getWrterNm());
	    satisfactionVO.setStsfdgCn(data.getStsfdgCn());
	    satisfactionVO.setStsfdg(data.getStsfdg());
	} else {
	    satisfactionVO.setWrterNm(restoreTyped(satisfactionVO.getWrterNm()));
	    satisfactionVO.setStsfdgCn(restoreTyped(satisfactionVO.getStsfdgCn()));
	}
	satisfactionVO.setUseAt(data.getUseAt());
	satisfactionVO.setFrstRegisterPnttm(data.getFrstRegisterPnttm());
	satisfactionVO.setFrstRegisterNm(data.getFrstRegisterNm());

	return "egovframework/com/cop/stf/EgovSatisfactionList";
    }

    /**
     * 익명 만족도조사 수정 페이지로 이동한다.
     *
     * @param satisfactionVO
     * @param model
     * @return
     *
     * @deprecated 이 경로를 부르는 화면이 없다. 익명 게시판 기능이 빠지면서 이동 대상(/cop/bbs/anonymous/*)도 없어져 동작하지 않는다. 삭제 예정.
     */
    @Deprecated
    @RequestMapping("/cop/stf/anonymous/selectSingleSatisfaction.do")
    public String selectAnonymousSingleSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, ModelMap model) {

	//------------------------------------------
	// JSP의 <head> 부분 처리 (javascript 생성)
	//------------------------------------------
	model.addAttribute("type", satisfactionVO.getType());	// head or body

	if ("head".equals(satisfactionVO.getType())) {
	    return "egovframework/com/cop/stf/EgovSatisfactionList";
	}
	////----------------------------------------

	model.addAttribute("anonymous", "true");

	satisfactionVO.setSubPageUnit(propertyService.getInt("pageUnit"));
	satisfactionVO.setSubPageSize(propertyService.getInt("pageSize"));

	PaginationInfo paginationInfo = new PaginationInfo();
	paginationInfo.setCurrentPageNo(satisfactionVO.getSubPageIndex());
	paginationInfo.setRecordCountPerPage(satisfactionVO.getSubPageUnit());
	paginationInfo.setPageSize(satisfactionVO.getSubPageSize());

	satisfactionVO.setSubFirstIndex(paginationInfo.getFirstRecordIndex());
	satisfactionVO.setSubLastIndex(paginationInfo.getLastRecordIndex());
	satisfactionVO.setSubRecordCountPerPage(paginationInfo.getRecordCountPerPage());

	// KISA 보안취약점 조치(KVE-2026-3650 유사) - 목록 조회와 같이 부모 글을 먼저 확인한다.
	// stsfdgNo 를 실어 보내 이 경로로 넘어오면 비밀글의 만족도 목록을 볼 수 있었다.
	BoardVO singleParent = new BoardVO();
	singleParent.setBbsId(satisfactionVO.getBbsId());
	singleParent.setNttId(satisfactionVO.getNttId());
	singleParent = egovArticleService.selectArticleDetailNoCount(singleParent);
	if (singleParent == null) {
		throw new EgovAccessDeniedException("권한이 없습니다.");
	}
	EgovAuthorizationHelper.assertArticleReadable(singleParent.getSecretAt(), singleParent.getFrstRegisterId());

	Map<String, Object> map = bbsSatisfactionService.selectSatisfactionList(satisfactionVO);
	int totCnt = Integer.parseInt((String)map.get("resultCnt"));

	paginationInfo.setTotalRecordCount(totCnt);

	model.addAttribute("resultList", map.get("resultList"));
	model.addAttribute("resultCnt", map.get("resultCnt"));
	model.addAttribute("summary", map.get("summary"));
	model.addAttribute("paginationInfo", paginationInfo);

	//-------------------------------
	// 패스워드 비교
	//-------------------------------
	String dbpassword = bbsSatisfactionService.getSatisfactionPassword(satisfactionVO);
	String enpassword = EgovFileScrty.encryptPassword(satisfactionVO.getConfirmPassword(), satisfactionVO.getStsfdgNo());

	if (!dbpassword.equals(enpassword)) {

	    model.addAttribute("subMsg", egovMessageSource.getMessage("cop.password.not.same.msg"));

	    satisfactionVO.setStsfdgNo("");
	    satisfactionVO.setStsfdgCn("");
	    satisfactionVO.setStsfdg(0);
	    satisfactionVO.setWrterNm("");

	} else {

	    Satisfaction data = bbsSatisfactionService.selectSatisfaction(satisfactionVO);

	    satisfactionVO.setStsfdgNo(data.getStsfdgNo());
	    satisfactionVO.setNttId(data.getNttId());
	    satisfactionVO.setBbsId(data.getBbsId());
	    satisfactionVO.setWrterId(data.getWrterId());
	    satisfactionVO.setWrterNm(data.getWrterNm());
	    // 2026.07.30 보안 조치 - 화면 모델에 저장 비밀번호를 싣지 않는다.
	    satisfactionVO.setStsfdgPassword(null);
	    satisfactionVO.setStsfdgCn(data.getStsfdgCn());
	    satisfactionVO.setStsfdg(data.getStsfdg());
	    satisfactionVO.setUseAt(data.getUseAt());
	    satisfactionVO.setFrstRegisterPnttm(data.getFrstRegisterPnttm());
	    satisfactionVO.setFrstRegisterNm(data.getFrstRegisterNm());
	}
	////-----------------------------

	return "egovframework/com/cop/stf/EgovSatisfactionList";
    }

    /**
     * 만족도조사를 수정한다.
     *
     * @param satisfactionVO
     * @param satisfaction
     * @param bindingResult
     * @param model
     * @return
     */
    @PostMapping("/cop/stf/updateSatisfaction.do")
    public String updateSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, @ModelAttribute("satisfaction") Satisfaction satisfaction,
	    BindingResult bindingResult, ModelMap model) {
		beanValidator.validate(satisfaction, bindingResult);

		LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

		if (bindingResult.hasErrors() || !isStsfdgSelected(satisfaction)) {
		    // 만족도 목록 화면이 subMsg 를 알림으로 보여 준다
		    model.addAttribute("subMsg", egovMessageSource.getMessage("comCopCmt.articleSatisfactionVO.validate.required"));
		    // 돌아간 화면에 입력한 값을 남긴다
		    model.addAttribute(KEEP_INPUT, Boolean.TRUE);

		    return "forward:/cop/bbs/selectArticleDetail.do";
		}

		if (isAuthenticated) {
		    // 작성자 본인만 수정 가능하도록 소유권 검증 (회원 만족도조사는 로그인 사용자 명의로만 등록됨)
		    Satisfaction stored = bbsSatisfactionService.selectSatisfaction(satisfactionVO);
		    String loginUniqId = (user == null || user.getUniqId() == null) ? "" : user.getUniqId();
		    if (stored == null || stored.getFrstRegisterId() == null
			    || !stored.getFrstRegisterId().equals(loginUniqId)) {
			model.addAttribute("subMsg", egovMessageSource.getMessage("errors.xss.checkerUser"));
			return "forward:/cop/bbs/selectArticleDetail.do";
		    }

		    satisfaction.setLastUpdusrId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));

		    satisfaction.setStsfdgPassword("");	// dummy

		    egovArticleService.assertBoardOpen(stored.getBbsId());
		    bbsSatisfactionService.updateSatisfaction(satisfaction);

		    satisfactionVO.setStsfdgCn("");
		    satisfactionVO.setStsfdgNo("");
		    satisfactionVO.setStsfdg(0);
		}

		return "forward:/cop/bbs/selectArticleDetail.do";
    }

    /**
     * 익명 만족도조사를 수정한다.
     *
     * @param satisfactionVO
     * @param satisfaction
     * @param bindingResult
     * @param model
     * @return
     *
     * @deprecated 이 경로를 부르는 화면이 없다. 익명 게시판 기능이 빠지면서 이동 대상(/cop/bbs/anonymous/*)도 없어져 동작하지 않는다. 삭제 예정.
     */
    @Deprecated
    @PostMapping("/cop/stf/anonymous/updateSatisfaction.do")
    public String updateAnonymousSatisfaction(@ModelAttribute("searchVO") SatisfactionVO satisfactionVO, @ModelAttribute("satisfaction") Satisfaction satisfaction,
	    BindingResult bindingResult, ModelMap model) {
		beanValidator.validate(satisfaction, bindingResult);
		// 2026.07.13 KISA 보안취약점 조치
		LoginVO _loginVO = EgovAuthorizationHelper.assertLoginUser();


		if (bindingResult.hasErrors()) {
		    model.addAttribute("msg", "작성자 및 만족도는 필수 입력값입니다.");

		    return "forward:/cop/bbs/anonymous/selectBoardArticle.do";
		}

		// 2026.07.30 보안 조치 - deleteAnonymousSatisfaction과 동일한 작성비밀번호 검증
		satisfactionVO.setStsfdgNo(satisfaction.getStsfdgNo());
		String dbpasswordForUpdate = bbsSatisfactionService.getSatisfactionPassword(satisfactionVO);
		String enpasswordForUpdate = EgovFileScrty.encryptPassword(satisfactionVO.getConfirmPassword(), satisfaction.getStsfdgNo());
		if (dbpasswordForUpdate == null || !dbpasswordForUpdate.equals(enpasswordForUpdate)) {
		    model.addAttribute("subMsg", egovMessageSource.getMessage("cop.password.not.same.msg"));
		    return "forward:/cop/bbs/anonymous/selectArticleDetail.do";
		}

		satisfaction.setLastUpdusrId("ANONYMOUS");
		satisfaction.setStsfdgPassword(EgovFileScrty.encryptPassword(satisfaction.getStsfdgPassword(), satisfaction.getStsfdgNo()));

		egovArticleService.assertBoardOpen(bbsSatisfactionService.selectSatisfaction(satisfactionVO).getBbsId());
		bbsSatisfactionService.updateSatisfaction(satisfaction);

		satisfactionVO.setStsfdgNo("");
		satisfactionVO.setStsfdgCn("");
		satisfactionVO.setStsfdg(0);
		satisfactionVO.setWrterNm("");

		return "forward:/cop/bbs/anonymous/selectBoardArticle.do";
    }

    /** 등록·수정이 글 상세로 forward 하면서 남긴 표시. 요청 파라미터가 아니라 요청 속성이므로 사용자가 보낼 수 없다 */
    private static boolean isKeepInput() {
	RequestAttributes request = RequestContextHolder.getRequestAttributes();
	return request != null && Boolean.TRUE.equals(request.getAttribute(KEEP_INPUT, RequestAttributes.SCOPE_REQUEST));
    }

    /** HTMLTagFilter 가 바꾼 글자를 입력한 대로 되돌린다. 입력란에 다시 보여 줄 때만 쓴다(화면은 c:out 으로 출력한다) */
    private static String restoreTyped(String value) {
	return egovframework.com.cmm.filter.HTMLTagFilterRequestWrapper.restore(EgovStringUtil.isNullToString(value));
    }

    /** 만족도는 1~5 중에서 골라야 한다. 고르지 않으면 0 이 들어온다 */
    private static boolean isStsfdgSelected(Satisfaction satisfaction) {
	return satisfaction.getStsfdg() >= 1 && satisfaction.getStsfdg() <= 5;
    }
}
