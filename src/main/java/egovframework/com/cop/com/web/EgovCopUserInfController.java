package egovframework.com.cop.com.web;

import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cop.com.service.EgovUserInfManageService;
import egovframework.com.cop.com.service.UserInfVO;
import javax.annotation.Resource;

/**
 * 협업기능에서 활용하는 사용자 정보 조회용 컨트롤러 클래스
 * @author 공통서비스개발팀 이삼섭
 * @since 2009.06.01
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.4.6   이삼섭          최초 생성
 *	 2011.07.21 안민정          커뮤니티 관련 메소드 분리 (->EgovCmyUserInfController)
 *
 * </pre>
 */
@Controller
public class EgovCopUserInfController {

	@Resource(name = "EgovUserInfManageService")
	private EgovUserInfManageService userInfService;

	@Resource(name = "propertiesService")
	protected EgovPropertyService propertyService;

	/**
	 * 사용자 정보에 대한 목록을 조회한다.
	 *
	 * @param userVO
	 * @param sessionVO
	 * @param model
	 * @return
	 */
	@RequestMapping("/cop/com/selectUserList.do")
	public String selectUserList(@ModelAttribute("searchVO") UserInfVO userVO, @RequestParam Map<String, Object> commandMap, ModelMap model) {
		// KISA 보안취약점 조치(KVE-2026-3619) - 로그인 확인, 조회 범위는 요청 값이 아닌 로그인 정보로 정한다.
		// 관리자(ROLE_ADMIN)는 전체, 그 외는 본인과 같은 부서 사용자만 조회하고 주소·우편번호·이메일은 내려주지 않는다.
		LoginVO loginVO = EgovAuthorizationHelper.assertLoginUser();
		boolean admin = EgovAuthorizationHelper.isAdmin();
		String orgnztId = loginVO.getOrgnztId();
		userVO.setAdminAt(admin ? "Y" : "N");
		userVO.setScopeUniqId(loginVO.getUniqId());
		userVO.setScopeOrgnztId(orgnztId == null || orgnztId.trim().isEmpty() ? null : orgnztId);

		String popFlag = (String) commandMap.get("PopFlag");
		String returnUrl = "egovframework/com/cop/com/EgovUserList";

		if ("Y".equals(popFlag)) {
			returnUrl = "egovframework/com/cop/com/EgovUserListPop";
		}

		userVO.setPageUnit(propertyService.getInt("pageUnit"));
		userVO.setPageSize(propertyService.getInt("pageSize"));

		PaginationInfo paginationInfo = new PaginationInfo();

		paginationInfo.setCurrentPageNo(userVO.getPageIndex());
		paginationInfo.setRecordCountPerPage(userVO.getPageUnit());
		paginationInfo.setPageSize(userVO.getPageSize());

		userVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
		userVO.setLastIndex(paginationInfo.getLastRecordIndex());
		userVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());

		Map<String, Object> map = userInfService.selectUserList(userVO);
		int totCnt = Integer.parseInt((String) map.get("resultCnt"));

		if (!admin && map.get("resultList") instanceof List) {
			for (Object row : (List<?>) map.get("resultList")) {
				if (row instanceof UserInfVO) {
					((UserInfVO) row).setUserZip("");
					((UserInfVO) row).setUserAdres("");
					((UserInfVO) row).setUserEmail("");
				}
			}
		}

		paginationInfo.setTotalRecordCount(totCnt);

		model.addAttribute("resultList", map.get("resultList"));
		model.addAttribute("resultCnt", map.get("resultCnt"));
		model.addAttribute("targetMethod", "selectUserList");
		model.addAttribute("trgetId", "");
		model.addAttribute("paginationInfo", paginationInfo);

		return returnUrl;
	}

}
