package egovframework.com.cop.cmy.web;

import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.beans.factory.annotation.Autowired;
import org.springmodules.validation.commons.DefaultBeanValidator;

import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.cmy.service.Community;
import egovframework.com.cop.cmy.service.CommunityVO;
import egovframework.com.cop.cmy.service.EgovCommuMasterService;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import javax.annotation.Resource;
import javax.servlet.http.HttpServletRequest;

/**
 * 커뮤니티 정보를 관리하기 위한 컨트롤러 클래스
 * @author 공통서비스개발팀 이삼섭
 * @since 2009.06.01
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *   -------       --------    ---------------------------
 *   2009.4.2	이삼섭          최초 생성
 *   2011.8.26	정진오			IncludedInfo annotation 추가
 *   2011.9.7	정진오			커뮤니티 탈퇴 요청이 정상적으로 이뤄지지 않은 사항 수정함
 *   							커뮤니티 탈퇴 요청시 승인자를 선택하므로 탈퇴 승인자가 자신이 될 수 없음에도
 *   							세션에서 가져온 값(탈퇴신청자)을 탈퇴승인자로 설정하도록 되어 있었음
 *   2016.06.13 김연호          표준프레임워크 v3.6 개선
 *   2022.11.11 김혜준          시큐어코딩 처리
 * </pre>
 */

@Controller
public class EgovCommuMasterController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

    @Resource(name = "EgovCommuMasterService")
    private EgovCommuMasterService egovCommuMasterService;

    @Resource(name = "propertiesService")
    protected EgovPropertyService propertyService;

    /** EgovMessageSource */
    @Resource(name = "egovMessageSource")
    EgovMessageSource egovMessageSource;

    //Logger log = Logger.getLogger(this.getClass());

	/**
     * 커뮤니티에 대한 목록을 조회한다.
     *
     * @param cmmntyVO
     * @param model
     * @return
     */
    @IncludedInfo(name="커뮤니티관리", order = 270 ,gid = 40)
    @RequestMapping("/cop/cmy/selectCommuMasterList.do")
    public String selectCommuMasterList(@ModelAttribute("searchVO") CommunityVO cmmntyVO, ModelMap model) {
	// 블로그 목록과 같이 로그인한 사용자만 조회할 수 있다.
	if (!Boolean.TRUE.equals(EgovUserDetailsHelper.isAuthenticated())) {
		return "redirect:/uat/uia/egovLoginUsr.do";
	}

	cmmntyVO.setPageUnit(propertyService.getInt("pageUnit"));
	cmmntyVO.setPageSize(propertyService.getInt("pageSize"));

	PaginationInfo paginationInfo = new PaginationInfo();

	paginationInfo.setCurrentPageNo(cmmntyVO.getPageIndex());
	paginationInfo.setRecordCountPerPage(cmmntyVO.getPageUnit());
	paginationInfo.setPageSize(cmmntyVO.getPageSize());

	cmmntyVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
	cmmntyVO.setLastIndex(paginationInfo.getLastRecordIndex());
	cmmntyVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());

	Map<String, Object> map = egovCommuMasterService.selectCommuMasterList(cmmntyVO);
	int totCnt = Integer.parseInt((String)map.get("resultCnt"));

	paginationInfo.setTotalRecordCount(totCnt);

	model.addAttribute("resultList", map.get("resultList"));
	model.addAttribute("resultCnt", map.get("resultCnt"));
	model.addAttribute("paginationInfo", paginationInfo);

	return "egovframework/com/cop/cmy/EgovCommuMasterList";
    }

    /**
     * 커뮤니티 등록을 위한 등록페이지로 이동한다.
     * 블로그와 같이 로그인한 사용자(일반회원·기업회원 포함)가 개설할 수 있다.
     *
     * @param cmmntyVO
     * @param model
     * @return
     */
    @GetMapping("/cop/cmy/insertCommuMasterView.do")
    public String insertCommuMasterView(@ModelAttribute("searchVO") CommunityVO cmmntyVO, ModelMap model) {
    	if (!Boolean.TRUE.equals(EgovUserDetailsHelper.isAuthenticated())) {
    		return "redirect:/uat/uia/egovLoginUsr.do";
    	}

    	model.addAttribute("commuMasterVO", new CommunityVO());

	return "egovframework/com/cop/cmy/EgovCommuMasterRegist";
    }

    /**
     * 커뮤니티 정보를 등록한다.
     * 블로그와 같이 로그인한 사용자가 계정당 1개만 개설할 수 있다. 관리자는 개수 제한을 받지 않는다.
     *
     * @param cmmntyVO
     * @param cmmnty
     * @param status
     * @param model
     * @return
     */
    @PostMapping("/cop/cmy/insertCommuMaster.do")
    public String insertCommuMaster(@ModelAttribute("searchVO") CommunityVO cmmntyVO, @ModelAttribute("commuMasterVO") Community community,
	    BindingResult bindingResult, ModelMap model) {
		beanValidator.validate(community, bindingResult);

		LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
   	 	// KISA 보안취약점 조치 (2018-12-10, 신용호)
        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

		String uniqId = user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId());

		restoreTyped(community);

		// 입력값 검증보다 먼저 개설 가능 여부를 확인한다.
		if (!EgovAuthorizationHelper.isAdmin() && egovCommuMasterService.existsCommuMasterByRegister(uniqId)) {
			model.addAttribute("commuMasterVO", new CommunityVO());
			model.addAttribute("message", egovMessageSource.getMessage("comCopCmy.validate.commuUserCheck"));
			return "egovframework/com/cop/cmy/EgovCommuMasterRegist";
		}

		if (bindingResult.hasErrors()) {
		    return "egovframework/com/cop/cmy/EgovCommuMasterRegist";
		}

		community.setRegistSeCode("REGC02");
		community.setFrstRegisterId(uniqId);

		// 커뮤니티와 개설자(운영자) 정보를 한 트랜잭션으로 등록한다.
		egovCommuMasterService.insertCommuMasterAndManager(community);

		return "forward:/cop/cmy/selectCommuMasterList.do";
    }

    /**
     * 커뮤니티에 대한 상세정보를 조회한다.
     *
     * @param cmmntyVO
     * @param model
     * @return
     */
    @PostMapping("/cop/cmy/selectCommuMasterDetail.do")
    public String selectCommuMasterDetail(@ModelAttribute("searchVO") CommunityVO cmmntyVO, ModelMap model, HttpServletRequest request) {
		if (!Boolean.TRUE.equals(EgovUserDetailsHelper.isAuthenticated())) {
			return "redirect:/uat/uia/egovLoginUsr.do";
		}

		CommunityVO result = egovCommuMasterService.selectCommuMaster(cmmntyVO);

		//-----------------------
		// 제공 URL
		//-----------------------
		result.setProvdUrl(request.getContextPath()+ "/cop/cmy/CommuMainPage.do?cmmntyId=" + result.getCmmntyId());
		////---------------------

		model.addAttribute("result", result);
		model.addAttribute("closedByAdmin", isClosedByAdmin(result));
		model.addAttribute("canEdit", canEdit(result));

		return "egovframework/com/cop/cmy/EgovCommuMasterDetail";
    }

    /**
     * 커뮤니티 정보 수정을 위한 수정페이지로 이동한다.
     *
     * @param cmmntyVO
     * @param model
     * @return
     */
    @PostMapping("/cop/cmy/updateCommuMasterView.do")
    public String updateCommuMasterView(@ModelAttribute("searchVO") CommunityVO cmmntyVO, ModelMap model) {

		LoginVO user = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		if (!Boolean.TRUE.equals(EgovUserDetailsHelper.isAuthenticated())) {
			return "redirect:/uat/uia/egovLoginUsr.do";
		}

		CommunityVO result = egovCommuMasterService.selectCommuMaster(cmmntyVO);

		// 개설자는 커뮤니티명·소개·사용여부를, 관리자는 남의 커뮤니티의 사용여부만 바꿀 수 있다.
		EgovAuthorizationHelper.requireTarget(result);
		if (!EgovAuthorizationHelper.isAdmin()) {
			EgovAuthorizationHelper.assertOwner(result.getFrstRegisterId());
			assertNotClosedByAdmin(result);
		}

		// 예전에 필터가 바꾼 채로 저장된 값도 입력란에는 입력한 글자로 보여 준다
		restoreTyped(result);
		model.addAttribute("commuMasterVO", result);
		model.addAttribute("useAtOnly", !EgovAuthorizationHelper.isOwner(result.getFrstRegisterId()));

		return "egovframework/com/cop/cmy/EgovCommuMasterUpdt";
    }

    /**
     * 커뮤니티 정보를 수정한다.
     *
     * @param cmmntyVO
     * @param status
     * @param model
     * @return
     */
    @PostMapping("/cop/cmy/updateCommuMaster.do")
    public String updateCommuMaster(@ModelAttribute("searchVO") CommunityVO cmmntyVO, @ModelAttribute("commuMasterVO") Community community,
	    BindingResult bindingResult, ModelMap model) {
		beanValidator.validate(community, bindingResult);

		LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		// KISA 보안취약점 조치 (2018-12-10, 신용호)
        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

		// 소유권(개설자) 검증 - 삭제와 같이 개설자 본인만 커뮤니티 설정을 수정할 수 있다.
		CommunityVO existingCommu = egovCommuMasterService.selectCommuMaster(cmmntyVO);
		EgovAuthorizationHelper.requireTarget(existingCommu);
		String uniqId = user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId());
		if (!EgovAuthorizationHelper.isOwner(existingCommu.getFrstRegisterId())) {
			// 개설자가 아닌 관리자는 수정화면에서 사용여부만 바꾼다. 관리자가 아니면 서비스가 거부한다.
			// 커뮤니티명·소개는 요청에 실려 와도 쓰지 않는다
			egovCommuMasterService.updateCommuUseAt(existingCommu.getCmmntyId(), community.getUseAt(), uniqId, EgovAuthorizationHelper.isAdmin());
			return "forward:/cop/cmy/selectCommuMasterList.do";
		}
		assertNotClosedByAdmin(existingCommu);

		restoreTyped(community);

		if (!"Y".equals(community.getUseAt()) && !"N".equals(community.getUseAt())) {
			bindingResult.rejectValue("useAt", "errors.required", new Object[] { "useAt" }, "useAt");
		}

		if (bindingResult.hasErrors()) {
		    model.addAttribute("result", existingCommu);
		    model.addAttribute("useAtOnly", false);

		    return "egovframework/com/cop/cmy/EgovCommuMasterUpdt";
		}

		community.setLastUpdusrId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));

		egovCommuMasterService.updateCommuMaster(community);

		return "forward:/cop/cmy/selectCommuMasterList.do";
    }

    /** 중지 상태이고 마지막으로 바꾼 사람이 개설자가 아니면 관리자가 중지한 커뮤니티이다 */
    private static boolean isClosedByAdmin(CommunityVO community) {
		String lastUpdusrId = EgovStringUtil.isNullToString(community.getLastUpdusrId());
		return "N".equals(community.getUseAt()) && !lastUpdusrId.isEmpty() && !lastUpdusrId.equals(community.getFrstRegisterId());
    }

    /**
     * 커뮤니티명·소개는 입력한 글자 그대로 저장한다(HTMLTagFilter 가 바꾼 글자를 되돌린다).
     * 이 값을 출력하는 화면은 모두 c:out 으로 이스케이프한다.
     */
    private static void restoreTyped(Community community) {
		community.setCmmntyNm(egovframework.com.cmm.filter.HTMLTagFilterRequestWrapper.restore(community.getCmmntyNm()));
		community.setCmmntyIntrcn(egovframework.com.cmm.filter.HTMLTagFilterRequestWrapper.restore(community.getCmmntyIntrcn()));
    }

    /** 관리자이거나, 개설자이면서 관리자가 중지하지 않은 커뮤니티일 때 수정화면을 쓸 수 있다 */
    private static boolean canEdit(CommunityVO community) {
		return EgovAuthorizationHelper.isAdmin()
				|| (EgovAuthorizationHelper.isOwner(community.getFrstRegisterId()) && !isClosedByAdmin(community));
    }

    private static void assertNotClosedByAdmin(CommunityVO community) {
		if (isClosedByAdmin(community)) {
			throw new EgovAccessDeniedException("관리자가 사용중지한 커뮤니티입니다.");
		}
    }

    /**
     * 커뮤니티 정보를 삭제한다.
     *
     * @param cmmntyVO
     * @param status
     * @param model
     * @return
     */
    @PostMapping("/cop/cmy/deleteCommuMaster.do")
    public String deleteCommuMaster(@ModelAttribute("searchVO") CommunityVO cmmntyVO, @ModelAttribute("commuMaster") Community community,
	    BindingResult bindingResult, ModelMap model) {

    	LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
    	Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

    	// 소유권(개설자) 검증 - 개설자 본인만 커뮤니티를 삭제할 수 있다.
    	CommunityVO existingCommu = egovCommuMasterService.selectCommuMaster(cmmntyVO);
    	EgovAuthorizationHelper.assertOwner(existingCommu == null ? null : existingCommu.getFrstRegisterId());

    	if (isAuthenticated) {
    		community.setLastUpdusrId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
    	    egovCommuMasterService.deleteBBSMasterInf(community);
    	}
    	return "forward:/cop/cmy/selectCommuMasterList.do";
        }

    /**
     * 포트릿을 위한 커뮤니티 정보 목록 정보를 조회한다.
     *
     * @param cmmntyVO
     * @param sessionVO
     * @param model
     * @return
     */
    @RequestMapping("/cop/cmy/selectCommuMasterListPortlet.do")
    public String selectCmmntyListPortlet(@ModelAttribute("searchVO") CommunityVO cmmntyVO, ModelMap model) {
	List<CommunityVO> result = egovCommuMasterService.selectCommuMasterListPortlet(cmmntyVO);

	model.addAttribute("resultList", result);

	return "egovframework/com/cop/cmy/EgovCommuMasterListPortlet";
    }
}
