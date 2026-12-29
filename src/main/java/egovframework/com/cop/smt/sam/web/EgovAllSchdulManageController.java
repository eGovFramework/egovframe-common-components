package egovframework.com.cop.smt.sam.web;

import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.psl.dataaccess.util.EgovMap;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;

import egovframework.com.cmm.ComDefaultVO;
import egovframework.com.cmm.ComOwnerScopeVO;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cop.smt.sam.service.EgovAllSchdulManageService;
import javax.annotation.Resource;
/**
 * 전체일정을 처리하는 Controller Class 구현
 * @author 공통서비스 장동한
 * @since 2009.04.10
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.4.10  장동한          최초 생성
 *   2011.8.26	정진오			IncludedInfo annotation 추가
 *
 * </pre>
 */

@Controller
public class EgovAllSchdulManageController {

	/** EgovMessageSource */
    @Resource(name="egovMessageSource")
    EgovMessageSource egovMessageSource;

	@Resource(name = "egovAllSchdulManageService")
	private EgovAllSchdulManageService egovAllSchdulManageService;

    /** EgovPropertyService */
    @Resource(name = "propertiesService")
    protected EgovPropertyService propertiesService;

	/**
	 * 전체일정을(를) 목록을 조회한다.
	 * @param searchVO
	 * @param commandMap
	 * @param model
	 * @return "egovframework/com/uss/olp/qrm/EgovAllSchdulManageList"
	 */
	@IncludedInfo(name="전체일정관리", order = 350 ,gid = 40)
	@RequestMapping(value = "/cop/smt/sam/EgovAllSchdulManageList.do")
	public String egovAllSchdulManageList(@ModelAttribute("searchVO") ComDefaultVO searchVO,
			@RequestParam Map<?, ?> commandMap, ModelMap model) {

    	/** EgovPropertyService.sample */
    	searchVO.setPageUnit(propertiesService.getInt("pageUnit"));
    	searchVO.setPageSize(propertiesService.getInt("pageSize"));

    	/** pageing */
    	PaginationInfo paginationInfo = new PaginationInfo();
		paginationInfo.setCurrentPageNo(searchVO.getPageIndex());
		paginationInfo.setRecordCountPerPage(searchVO.getPageUnit());
		paginationInfo.setPageSize(searchVO.getPageSize());

		searchVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
		searchVO.setLastIndex(paginationInfo.getLastRecordIndex());
		searchVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());

		// 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639 유사) - 다른 사람의 개인일정은 목록·건수에서 제외한다(개인일정 상세·목록과 같은 기준).
		LoginVO loginVO = EgovAuthorizationHelper.assertLoginUser();
		// KISA 보안취약점 조치(KVE-2026-3620) - 부서일정도 본인 부서 것만 조회한다(부서일정 목록과 같은 기준). 관리자는 전체.
		ComOwnerScopeVO scopeVO = ComOwnerScopeVO.of(searchVO, loginVO.getUniqId(), loginVO.getOrgnztId(), EgovAuthorizationHelper.isAdmin());

        List<EgovMap> resultList = egovAllSchdulManageService.selectAllSchdulManageeList(scopeVO);
        model.addAttribute("resultList", resultList);

        model.addAttribute("searchKeyword", commandMap.get("searchKeyword") == null ? "" : (String)commandMap.get("searchKeyword"));
        model.addAttribute("searchCondition", commandMap.get("searchCondition") == null ? "" : (String)commandMap.get("searchCondition"));

        int totCnt = egovAllSchdulManageService.selectAllSchdulManageListCnt(scopeVO);
		paginationInfo.setTotalRecordCount(totCnt);
        model.addAttribute("paginationInfo", paginationInfo);

		return "egovframework/com/cop/smt/sam/EgovAllSchdulManageList";
	}

}


