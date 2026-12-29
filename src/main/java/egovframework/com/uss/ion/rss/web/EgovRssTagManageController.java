package egovframework.com.uss.ion.rss.web;

import egovframework.com.cmm.annotation.RequireAdmin;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.beans.factory.annotation.Autowired;
import org.springmodules.validation.commons.DefaultBeanValidator;

import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uss.ion.rss.service.EgovRssTagManageService;
import egovframework.com.uss.ion.rss.service.RssManage;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import javax.annotation.Resource;

/**
 * RSS태그관리를 처리하는 Controller Class 구현
 * @author 공통서비스 장동한
 * @since 2010.06.16
 * @version 1.0
 * @see <pre>
 * &lt;&lt; 개정이력(Modification Information) &gt;&gt;
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2010.06.16  장동한          최초 생성
 *   2011.8.26	정진오			IncludedInfo annotation 추가
 *
 * </pre>
 */

@Controller
public class EgovRssTagManageController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

    /** EgovMessageSource */
    @Resource(name = "egovMessageSource")
    EgovMessageSource egovMessageSource;

    /** egovOnlinePollService */
    @Resource(name = "egovRssManageService")
    private EgovRssTagManageService egovRssManageService;

    /** EgovPropertyService */
    @Resource(name = "propertiesService")
    protected EgovPropertyService propertiesService;

    /**
     * RSS태그관리 목록을 조회한다.
     * @param commandMap -Request Variable
     * @param model -Spring 제공하는 ModelMap
     * @return String -리턴 URL
     * @throws Exception
     */
    @RequestMapping(value = "/uss/ion/rss/listRssTagManageTableColumnList.do")
    @RequireAdmin
    public String EgovRssTagManageTableColumnList(@RequestParam Map<?, ?> commandMap,
            ModelMap model) throws Exception {

    	String sDbType = egovMessageSource.getMessage("Globals.DbType");
    	String sTableName = commandMap.get("tableName") == null ? "" : (String) commandMap.get("tableName");

    	HashMap<String, String> hmParam =  new HashMap<>();

    	hmParam.put("dbType", sDbType);
    	hmParam.put("tableName", sTableName);

    	ArrayList<?> arrListResult = (ArrayList<?>)egovRssManageService.selectRssTagManageTableColumnList(hmParam);

    	model.addAttribute("ColumnList",arrListResult);
    	return "egovframework/com/uss/ion/rss/EgovRssTagManageTableColumnList";
	}

    /**
     * RSS태그관리 목록을 조회한다.
     * @param commandMap -Request Variable
     * @param rssManage -RSS태그관리 객체
     * @param model -Spring 제공하는 ModelMap
     * @return String -리턴 URL
     * @throws Exception
     */
    @IncludedInfo(name="RSS태그관리", listUrl="/uss/ion/rss/listRssTagManage.do", order = 820 ,gid = 50)
    @RequestMapping("/uss/ion/rss/listRssTagManage.do")
    public String EgovRssTagManageList(
            @RequestParam Map<?, ?> commandMap,
            @RequestParam(value = "checkList", required=false) List<String> checkList,
            @ModelAttribute("rssManage") RssManage rssManage, ModelMap model)
            throws Exception {

    	//변수 설정
    	String sCmd = commandMap.get("cmd") == null ? "" : (String) commandMap.get("cmd");

		//Spring Security 사용자권한 처리
	    Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
	    if (!isAuthenticated) {
	        model.addAttribute("message", egovMessageSource.getMessage("fail.common.login"));
	        return "redirect:/uat/uia/egovLoginUsr.do";
	    }

        //로그인 객체 선언
        LoginVO loginVO = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

        //삭제 모드로 실행시
        if(sCmd.equals("del")){
			// 진입점은 개방, 삭제는 관리자 전용 유지
			EgovAuthorizationHelper.assertAdmin();
			// 2026.07.13 KISA 보안취약점 조치 - 삭제는 POST만 허용
			javax.servlet.http.HttpServletRequest _req = ((org.springframework.web.context.request.ServletRequestAttributes) org.springframework.web.context.request.RequestContextHolder.currentRequestAttributes()).getRequest();
			if (!"POST".equalsIgnoreCase(_req.getMethod())) {
				throw new org.springframework.web.HttpRequestMethodNotSupportedException(_req.getMethod());
			}
			// 일괄 삭제: 관리자끼리는 신뢰하므로 등록자 대신 모든 건이 있는지만 먼저 확인한 뒤 삭제한다.
			for(String checkData : checkList) {
				RssManage target = new RssManage();
				target.setRssId(checkData);
				EgovAuthorizationHelper.requireTarget(egovRssManageService.selectRssTagManageDetail(target));
			}

        	for(String checkData : checkList) {

        		rssManage.setFrstRegisterId(loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId()));
	            rssManage.setLastUpdusrId(loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId()));
	            rssManage.setRssId(checkData);

	            egovRssManageService.deleteRssTagManage(rssManage);
            }

	        //페이지 인텍스 설정
	        rssManage.setPageIndex(1);
        }

        // 검색 조건 설정
        String searchKeyword = commandMap.get("searchKeyword") == null ? "" : (String) commandMap.get("searchKeyword");
        String searchCondition = commandMap.get("searchCondition") == null ? "" : (String) commandMap.get("searchCondition");
        rssManage.setSearchKeyword(searchKeyword);
        rssManage.setSearchCondition(searchCondition);

        /** EgovPropertyService.sample */
        rssManage.setPageUnit(propertiesService.getInt("pageUnit"));
        rssManage.setPageSize(propertiesService.getInt("pageSize"));

        /** pageing */
        PaginationInfo paginationInfo = new PaginationInfo();
        paginationInfo.setCurrentPageNo(rssManage.getPageIndex());
        paginationInfo.setRecordCountPerPage(rssManage.getPageUnit());
        paginationInfo.setPageSize(rssManage.getPageSize());

        rssManage.setFirstIndex(paginationInfo.getFirstRecordIndex());
        rssManage.setLastIndex(paginationInfo.getLastRecordIndex());
        rssManage.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());

        List<?> reusltList = egovRssManageService.selectRssTagManageList(rssManage);
        model.addAttribute("resultList", reusltList);

        model.addAttribute("searchKeyword", searchKeyword);
        model.addAttribute("searchCondition", searchCondition);

        int totCnt = egovRssManageService.selectRssTagManageListCnt(rssManage);
        paginationInfo.setTotalRecordCount(totCnt);
        model.addAttribute("paginationInfo", paginationInfo);

    	return "egovframework/com/uss/ion/rss/EgovRssTagManageList";

    }

    /**
     * RSS태그관리 목록을 상세조회 조회한다.
     * @param rssManage -RSS태그관리 객체
     * @param commandMap -Request Variable
     * @param model -Spring 제공하는 ModelMap
     * @return String -리턴 URL
     * @throws Exception
     */
    @PostMapping("/uss/ion/rss/detailRssTagManage.do")
    @RequireAdmin
	public String EgovRssTagManageDetail(
            RssManage rssManage, @RequestParam Map<?, ?> commandMap,
            ModelMap model) throws Exception {

        String sLocationUrl = "egovframework/com/uss/ion/rss/EgovRssTagManageDetail";

        String sCmd = commandMap.get("cmd") == null ? "" : (String) commandMap.get("cmd");

        if (sCmd.equals("del")) {
			// 2026.07.13 KISA 보안취약점 조치 - 삭제는 POST만 허용
			javax.servlet.http.HttpServletRequest _req = ((org.springframework.web.context.request.ServletRequestAttributes) org.springframework.web.context.request.RequestContextHolder.currentRequestAttributes()).getRequest();
			if (!"POST".equalsIgnoreCase(_req.getMethod())) {
				throw new org.springframework.web.HttpRequestMethodNotSupportedException(_req.getMethod());
			}
            egovRssManageService.deleteRssTagManage(rssManage);
            sLocationUrl = "redirect:/uss/ion/rss/listRssTagManage.do";
        } else {
            //상세정보 불러오기
        	RssManage rssManages = egovRssManageService.selectRssTagManageDetail(rssManage);
            model.addAttribute("rssManage", rssManages);
        }

        return sLocationUrl;

    }

    /**
     * RSS태그관리를 수정한다.
     * @param commandMap -Request Variable
     * @param rssManage -RSS태그관리 객체
     * @param BindingResult	-Validator 하기위한 객체
     * @param model -Spring 제공하는 ModelMap
     * @return String -리턴 URL
     * @throws Exception
     */
    @PostMapping("/uss/ion/rss/updtRssTagManage.do")
    @RequireAdmin
	public String EgovRssTagManageModify(
            @RequestParam Map<?, ?> commandMap,
            @ModelAttribute("rssManage") RssManage rssManage,
            BindingResult bindingResult, ModelMap model) throws Exception {
            // 0. Spring Security 사용자권한 처리
            Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
            if (!isAuthenticated) {
                model.addAttribute("message", egovMessageSource.getMessage("fail.common.login"));
                return "redirect:/uat/uia/egovLoginUsr.do";
            }

            // 로그인 객체 선언
            LoginVO loginVO = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

            String sLocationUrl = "egovframework/com/uss/ion/rss/EgovRssTagManageUpdt";

            String sCmd = commandMap.get("cmd") == null ? "" : (String) commandMap.get("cmd");

            if (sCmd.equals("save")) {

                // 2026.07.13 KISA 보안취약점 조치와 동일 기준 - 삭제와 같이 관리자만 수정 가능
                EgovAuthorizationHelper.assertAdmin();


                beanValidator.validate(rssManage, bindingResult);
                if(bindingResult.hasErrors()){
                	//테이블 목록 불러오기
                	model.addAttribute("trgetSvcTableList", egovRssManageService.selectRssTagManageTableList());
                	model.addAttribute("rssManage", rssManage);
                    return sLocationUrl;
                }
                //아이디 설정
                rssManage.setFrstRegisterId(loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId()));
                rssManage.setLastUpdusrId(loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId()));
                //저장
                egovRssManageService.updateRssTagManage(rssManage);
                sLocationUrl = "forward:/uss/ion/rss/listRssTagManage.do";
            } else {

            	//테이블 목록 불러오기
            	model.addAttribute("trgetSvcTableList", egovRssManageService.selectRssTagManageTableList());

                //수정정보 불러오기
                RssManage rssManageVO = egovRssManageService.selectRssTagManageDetail(rssManage);
                model.addAttribute("rssManage", rssManageVO);
            }

            return sLocationUrl;
    }

    /**
     * RSS태그관리를 등록 전 단계처리
     * @param rssManage -RSS태그관리 객체
     * @param model -Spring 제공하는 ModelMap
     * @return String -리턴 URL
     * @throws Exception
     */
    @PostMapping("/uss/ion/rss/insertRssTagManageView.do")
    @RequireAdmin
    public String insertRssTagManageView(
            @ModelAttribute("rssManage") RssManage rssManage,
            ModelMap model) throws Exception {

            // 0. Spring Security 사용자권한 처리
            Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
            if (!isAuthenticated) {
                model.addAttribute("message", egovMessageSource.getMessage("fail.common.login"));
                return "redirect:/uat/uia/egovLoginUsr.do";
            }

            //테이블 목록 불러오기
            model.addAttribute("trgetSvcTableList", egovRssManageService.selectRssTagManageTableList());
            model.addAttribute("rssManage", rssManage);

            return "egovframework/com/uss/ion/rss/EgovRssTagManageRegist";
    }

    /**
     * RSS태그관리를 등록한다.
     * @param rssManage -RSS태그관리 객체
     * @param BindingResult	-Validator 하기위한 객체
     * @param model -Spring 제공하는 ModelMap
     * @return String -리턴 URL
     * @throws Exception
     */
    @PostMapping("/uss/ion/rss/insertRssTagManage.do")
    @RequireAdmin
    public String insertRssTagManage(
            @ModelAttribute("rssManage") RssManage rssManage,
            BindingResult bindingResult, ModelMap model) throws Exception {
            beanValidator.validate(rssManage, bindingResult);

            // 0. Spring Security 사용자권한 처리
            Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
            if (!isAuthenticated) {
                model.addAttribute("message", egovMessageSource.getMessage("fail.common.login"));
                return "redirect:/uat/uia/egovLoginUsr.do";
            }

            // 2026.07.13 KISA 보안취약점 조치와 동일 기준 - 삭제와 같이 관리자만 등록 가능
            EgovAuthorizationHelper.assertAdmin();

            // 로그인 객체 선언
            LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();

            String sLocationUrl = "egovframework/com/uss/ion/rss/EgovRssTagManageRegist";

            if(bindingResult.hasErrors()){
                //테이블 목록 불러오기
                model.addAttribute("trgetSvcTableList", egovRssManageService.selectRssTagManageTableList());
                model.addAttribute("rssManage", rssManage);
                return sLocationUrl;
            }

            //아이디 설정
            rssManage.setFrstRegisterId(loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId()));
            rssManage.setLastUpdusrId(loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId()));
            //저장
            egovRssManageService.insertRssTagManage(rssManage);

            return "forward:/uss/ion/rss/listRssTagManage.do";
    }


}
