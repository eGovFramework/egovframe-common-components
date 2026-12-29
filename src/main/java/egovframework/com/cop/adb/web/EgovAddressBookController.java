package egovframework.com.cop.adb.web;

import java.util.HashSet;
import java.util.Set;
import java.util.HashMap;
import egovframework.com.cmm.util.EgovAuthorizationHelper;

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

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.adb.service.AddressBook;
import egovframework.com.cop.adb.service.AddressBookUser;
import egovframework.com.cop.adb.service.AddressBookUserVO;
import egovframework.com.cop.adb.service.AddressBookVO;
import egovframework.com.cop.adb.service.EgovAddressBookService;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import javax.annotation.Resource;

/**
 * 주소록정보를 관리하기 위한 컨트롤러 클래스
 * @author 공통컴포넌트팀 윤성록
 * @since 2009.09.25
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.9.25   윤성록      최초 생성
 *   2011.8.26	 정진오		 IncludedInfo annotation 추가
 *   2016.12.13  최두영      클래스명 변경
 *   2022.11.11  김혜준      시큐어코딩 처리
 *   2026.08.31  이백행          [2026년 컨트리뷰션] 불필요한 예외 제거
 * </pre>
 */

@Controller
public class EgovAddressBookController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

    @Resource(name = "EgovAdressBookService")
    private EgovAddressBookService adbkService;

    @Resource(name = "propertiesService")
    protected EgovPropertyService propertyService;

     /**
     * 주소록 정보에 대한 목록을 조회한다.
     *
     * @param adbkVO
     * @param status
     * @param model
     * @return
     */
    @IncludedInfo(name="주소록관리", order = 380, gid = 40)
    @RequestMapping("/cop/adb/selectAdbkList.do")
    public String selectAdressBookList(@ModelAttribute("searchVO") AddressBookVO adbkVO, ModelMap model) {

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

        adbkVO.setPageUnit(propertyService.getInt("pageUnit"));
        adbkVO.setPageSize(propertyService.getInt("pageSize"));

        PaginationInfo paginationInfo = new PaginationInfo();

        paginationInfo.setCurrentPageNo(adbkVO.getPageIndex());
        paginationInfo.setRecordCountPerPage(adbkVO.getPageUnit());
        paginationInfo.setPageSize(adbkVO.getPageSize());

        adbkVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
        adbkVO.setLastIndex(paginationInfo.getLastRecordIndex());
        adbkVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());
        adbkVO.setWrterId(user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        adbkVO.setTrgetOrgnztId(user == null ? "" : EgovStringUtil.isNullToString(user.getOrgnztId()));

        Map<String, Object> map = adbkService.selectAdressBookList(adbkVO);
        int totCnt = Integer.parseInt((String)map.get("resultCnt"));


        paginationInfo.setTotalRecordCount(totCnt);

        model.addAttribute("resultList", map.get("resultList"));
        model.addAttribute("resultCnt", map.get("resultCnt"));
        model.addAttribute("userId", user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        model.addAttribute("paginationInfo", paginationInfo);

        return "egovframework/com/cop/adb/EgovAddressBookList";
    }

    /**
     * 주소록 정보에 대한 목록을 조회한다.(마이페이지 적용)
     *
     * @param adbkVO
     * @param status
     * @param model
     * @return
     */
    @RequestMapping("/cop/adb/selectAdbkMainList.do")
    public String selectAdressBookmainList(@ModelAttribute("searchVO") AddressBookVO adbkVO, ModelMap model) {

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

        adbkVO.setPageUnit(propertyService.getInt("pageUnit"));
        adbkVO.setPageSize(propertyService.getInt("pageSize"));

        PaginationInfo paginationInfo = new PaginationInfo();

        paginationInfo.setCurrentPageNo(adbkVO.getPageIndex());
        paginationInfo.setRecordCountPerPage(adbkVO.getPageUnit());
        paginationInfo.setPageSize(adbkVO.getPageSize());


        adbkVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
        adbkVO.setLastIndex(paginationInfo.getLastRecordIndex());
        adbkVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());
        adbkVO.setWrterId(user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        adbkVO.setTrgetOrgnztId(user == null ? "" : EgovStringUtil.isNullToString(user.getOrgnztId()));

        Map<String, Object> map = adbkService.selectAdressBookList(adbkVO);
        int totCnt = Integer.parseInt((String)map.get("resultCnt"));
        paginationInfo.setTotalRecordCount(totCnt);

        model.addAttribute("resultList", map.get("resultList"));
        model.addAttribute("resultCnt", map.get("resultCnt"));
        model.addAttribute("paginationInfo", paginationInfo);

        return "egovframework/com/cop/adb/EgovAddressBookMainList";
    }

    /**
     * 주소록등록 화면으로 이동한다.
     *
     * @param adbkVO
     * @param status
     * @param model
     * @return
     */
    @PostMapping("/cop/adb/addAdbkInf.do")
    public String addAdressBook(
    		@ModelAttribute("searchVO") AddressBookVO adbkVO,
    		@ModelAttribute("adbk") AddressBookVO addressBookVO,
    		ModelMap model) {
        return "egovframework/com/cop/adb/EgovAddressBookRegist";
    }

    /**
     * 주소록을 삭제한다.
     *
     * @param adbkVO
     * @param status
     * @param model
     * @return
     */
	@PostMapping("/cop/adb/deleteAdbkInf.do")
    public String deleteAdressBook(@ModelAttribute("searchVO") AddressBookVO adbkVO, ModelMap model) {

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

        AddressBook adbk = adbkService.selectAdressBook(adbkVO);
        EgovAuthorizationHelper.assertOwnerById(adbk == null ? null : adbk.getWrterId());

        adbk.setUseAt("N");
        adbk.setLastUpdusrId(user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        adbkService.deleteAdressBook(adbk);

        return "forward:/cop/adb/selectAdbkList.do";
    }

    /**
     * 주소록의 구성원을 추가한다.
     *
     * @param userVO
     * @param adbkVO
     * @param checkCnd
     * @param status
     * @param model
     * @return
     */
	@PostMapping("/cop/adb/addUser.do")
    public String addUser(@ModelAttribute("searchVO") AddressBookVO adbkVO, @ModelAttribute("adbkUserVO") AddressBookUserVO adbkUserVO,
            @RequestParam("checkCnd")String checkCnd, ModelMap model) {

        Map<String, Object> memberScope = memberScope(adbkVO);

        String[] tempId = EgovStringUtil.isNullToString(adbkUserVO.getUserId()).split(",");

        for (String element : tempId) {
            if(!element.equals("")){
                AddressBookUser adbkUser = findSelectableMember(element, memberScope);
                if (adbkUser != null) {
                    adbkVO.getAdbkMan().add(adbkUser);
                }
            }
        }
        
        // 2026.03.23 kisa 보안점검 대응 조치
        if("regist".equals(checkCnd)) {
			return "egovframework/com/cop/adb/EgovAddressBookRegist";
		} else{
            model.addAttribute("writer" , true);
            return "egovframework/com/cop/adb/EgovAddressBookUpdt";
        }
    }

    /**
     * 주소록의 구성원을 삭제한다.
     *
     * @param userVO
     * @param adbkVO
     * @param checkCnd
     * @param checkWord
     * @param status
     * @param model
     * @return
     */
    @PostMapping("/cop/adb/deleteUser.do")
    public String deleteUser( @ModelAttribute("searchVO") AddressBookVO adbkVO, @ModelAttribute("adbkUserVO") AddressBookUserVO adbkUserVO,
            @RequestParam("checkWord")String checkWord, @RequestParam("checkCnd")String checkCnd, ModelMap model) {

        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

        Map<String, Object> memberScope = memberScope(adbkVO);

        String[] tempId = EgovStringUtil.isNullToString(adbkUserVO.getUserId()).split(",");

        String id = "";

        for (String element : tempId) {

            if(element.equals(checkWord)){
                continue;
            }

            if(!element.equals("")){
                AddressBookUser adbkUser = findSelectableMember(element, memberScope);
                if (adbkUser != null) {
                    adbkVO.getAdbkMan().add(adbkUser);
                }
            }

            id += element + ",";
        }

        adbkUserVO.setUserId(id);


        // 2026.03.23 kisa 보안점검 대응 조치
        if("regist".equals(checkCnd)) {
			return "egovframework/com/cop/adb/EgovAddressBookRegist";
		} else{
            model.addAttribute("writer" , true);
            return "egovframework/com/cop/adb/EgovAddressBookUpdt";
        }
    }


    /**
     * 주소록 구성원 찾기 팝업화면으로 이동한다.
     *
     * @param commandMap
     * @param model
     * @return
     */
    @RequestMapping("/cop/adb/openPopup.do")
    public String openPopupWindow(@RequestParam Map<String, Object> commandMap, ModelMap model) {

        String requestUrl = (String)commandMap.get("requestUrl");

        // iframe src로 그대로 반영되므로, 외부 URL/스킴 URI(javascript:, data: 등)를 차단하고
        // 애플리케이션 내부의 절대경로만 허용한다.
        if (!isSafeInternalUrl(requestUrl)) {
            return "egovframework/com/cmm/error/accessDenied";
        }

        String width = (String)commandMap.get("width");
        String height = (String)commandMap.get("height");

        model.addAttribute("requestUrl", requestUrl);
        model.addAttribute("width", width);
        model.addAttribute("height", height);

        return "egovframework/com/cop/adb/EgovModalPopupFrame";
  }

    /**
     * openPopup.do의 requestUrl이 iframe src로 그대로 반영되므로,
     * 애플리케이션 내부의 절대경로("/"로 시작)만 허용하고 외부 URL이나
     * javascript:/data: 등 스킴 URI를 차단한다.
     *
     * @param url 검증할 요청 URL
     * @return 내부 절대경로이면 true
     */
    private boolean isSafeInternalUrl(String url) {
        if (url == null) {
            return false;
        }
        String trimmed = url.trim();
        if (trimmed.isEmpty()) {
            return false;
        }
        if (!trimmed.startsWith("/") || trimmed.startsWith("//") || trimmed.startsWith("/\\") || trimmed.contains(":")) {
            return false;
        }
        return true;
    }


    /**
     * 주소록 등록가능한 구성원을 조회한다.
     *
     * @param adbkUserVO
     * @param commandMap
     * @param model
     * @return
     */
    @RequestMapping("/cop/adb/selectManList.do")
    public String selectUserList(@ModelAttribute("searchVO") AddressBookUserVO adbkUserVO, @RequestParam Map<String, Object> commandMap, ModelMap model) {

        // 2026.12.10 구성원 후보는 로그인 사용자의 범위 안에서만 조회한다. 요청 값은 쓰지 않는다.
        applyListScope(adbkUserVO);

        if(adbkUserVO.getSearchCnd() == null || adbkUserVO.getSearchCnd().equals("")){
            adbkUserVO.setSearchCnd("0");
        }

        adbkUserVO.setPageUnit(propertyService.getInt("pageUnit"));
        adbkUserVO.setPageSize(propertyService.getInt("pageSize"));

        PaginationInfo paginationInfo = new PaginationInfo();

        paginationInfo.setCurrentPageNo(adbkUserVO.getPageIndex());
        paginationInfo.setRecordCountPerPage(adbkUserVO.getPageUnit());
        paginationInfo.setPageSize(adbkUserVO.getPageSize());

        adbkUserVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
        adbkUserVO.setLastIndex(paginationInfo.getLastRecordIndex());
        adbkUserVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());

        Map<String, Object> map = null;

        int totCnt = 0;
        if(adbkUserVO.getSearchCnd().equals("0")){
            map = adbkService.selectManList(adbkUserVO);
            //2017.03.03 	조성원 	시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
            totCnt = Integer.parseInt(EgovStringUtil.nullConvertInt(map.get("resultCnt")));
            paginationInfo.setTotalRecordCount(totCnt);
        }else{
            map = adbkService.selectCardList(adbkUserVO);
            //2017.03.03 	조성원 	시큐어코딩(ES)-부적절한 예외 처리[CWE-253, CWE-440, CWE-754]
            totCnt = Integer.parseInt(EgovStringUtil.nullConvertInt(map.get("resultCnt")));
            paginationInfo.setTotalRecordCount(totCnt);
        }

        model.addAttribute("resultList", map.get("resultList"));
        model.addAttribute("resultCnt", map.get("resultCnt"));
        model.addAttribute("paginationInfo", paginationInfo);

        return "egovframework/com/cop/adb/EgovAddressBookPopup";
    }


    /**
     * 주소록상세조회수정 화면으로 이동한다.
     *
     * @param adbkUserVO
     * @param commandMap
     * @param model
     * @return
     */
    @PostMapping("/cop/adb/updateAdbkInf.do")
    public String updateAdbkInf(@ModelAttribute("searchVO") AddressBookVO adbkVO, ModelMap model) {

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

        AddressBookVO tempAdbkVO = adbkService.selectAdressBook(adbkVO);

        // 서비스가 조회 결과 없음을 그대로 돌려주므로(EgovAddressBookServiceImpl 의 null 검사)
        // 확인한 뒤 사용한다. 없는 주소록이면 목록으로 돌려보낸다.
        if (tempAdbkVO == null) {
            return "forward:/cop/adb/selectAdbkList.do";
        }

        AddressBookUserVO adbkUserVO = new AddressBookUserVO();

        boolean writer = false;
        String id = "";

        for (AddressBookUser element : tempAdbkVO.getAdbkMan()) {
            if( element.getNcrdId() == null){
                element.setNcrdId("");
            } else {
            	element.setNcrdId(element.getNcrdId().trim());
            }
            if( element.getEmplyrId() == null){
                element.setEmplyrId("");
            }
        }
        for (AddressBookUser element : tempAdbkVO.getAdbkMan()) {

            if(element.getEmplyrId().equals(""))
                    {
                id += element.getNcrdId() + ",";
            }else{
                id += element.getEmplyrId() + ",";
            }
        }

        adbkUserVO.setUserId(id);

        if(tempAdbkVO.getWrterId().equals(user == null ? "" : EgovStringUtil.isNullToString(user.getId()))){
            writer = true;
        }

        // 저장·삭제와 같이 작성자 본인만 연다
        EgovAuthorizationHelper.assertOwnerById(tempAdbkVO.getWrterId());
		model.addAttribute("searchVO", tempAdbkVO);
        model.addAttribute("adbkUserVO", adbkUserVO);
        model.addAttribute("writer" , writer);
        return "egovframework/com/cop/adb/EgovAddressBookUpdt";
    }

    /**
     * 주소록 정보를 등록한다.
     *
     * @param adbkVO
     * @param adbkUserVO
     * @param status
     * @param bindingResult
     * @param model
     * @return
     */
    @PostMapping("/cop/adb/RegistAdbkInf.do")
    public String registadbk(@ModelAttribute("searchVO") AddressBookVO adbkVO, BindingResult bindingResult, 
    		@ModelAttribute("adbkUserVO") AddressBookUserVO adbkUserVO,
    		ModelMap model) {
        beanValidator.validate(adbkVO, bindingResult);

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

        // 구성원 정보 로드
        Map<String, Object> memberScope = memberScope(adbkVO);
        String[] tempId = EgovStringUtil.isNullToString(adbkUserVO.getUserId()).split(",");

        for (String element : tempId) {
            if(!element.equals("")){
                AddressBookUser adbkUser = findSelectableMember(element, memberScope);
                if (adbkUser != null) {
                    adbkVO.getAdbkMan().add(adbkUser);
                }
            }
        }

        if (bindingResult.hasErrors()) {
            return "egovframework/com/cop/adb/EgovAddressBookRegist";
        }

        adbkVO.setWrterId(user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        adbkVO.setFrstRegisterId(user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        adbkVO.setLastUpdusrId(user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        // 2022.11.11 시큐어코딩 처리
        adbkVO.setTrgetOrgnztId(user == null ? "" : EgovStringUtil.isNullToString(user.getOrgnztId()));

        adbkService.insertAdressBook(adbkVO);

        return "forward:/cop/adb/selectAdbkList.do";
    }

    /**
     * 주소록 정보를 수정한다.
     *
     * @param adbkVO
     * @param adbkUserVO
     * @param status
     * @param bindingResult
     * @param model
     * @return
     */
    @PostMapping("/cop/adb/UpdateAddressBook.do")
    public String updateAdressBook(@ModelAttribute("searchVO") AddressBookVO adbkVO, BindingResult bindingResult,
    		@ModelAttribute("adbkUserVO") AddressBookUserVO adbkUserVO,
    		ModelMap model) {
        beanValidator.validate(adbkVO, bindingResult);

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();
        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

        AddressBookVO savedAdbk = adbkService.selectAdressBook(adbkVO);
        EgovAuthorizationHelper.assertOwnerById(savedAdbk == null ? null : savedAdbk.getWrterId());

        // 구성원 정보 로드
        Map<String, Object> memberScope = memberScope(adbkVO);
        String[] tempId = EgovStringUtil.isNullToString(adbkUserVO.getUserId()).split(",");

        for (String element : tempId) {
            if(!element.equals("")){
                AddressBookUser adbkUser = findSelectableMember(element, memberScope);
                if (adbkUser != null) {
                    adbkVO.getAdbkMan().add(adbkUser);
                }
            }
        }

        if (bindingResult.hasErrors()) {
            model.addAttribute("writer", true);
            return "egovframework/com/cop/adb/EgovAddressBookUpdt";
        }

        adbkVO.setLastUpdusrId(user == null ? "" : EgovStringUtil.isNullToString(user.getId()));
        adbkVO.setUseAt("Y");
        adbkService.updateAdressBook(adbkVO);

        return "forward:/cop/adb/selectAdbkList.do";
    }

    /**
     * 2026.12.10 구성원 찾기 목록의 조회 범위를 로그인 정보로 정한다.
     * 사용자는 본인과 같은 부서 직원(관리자는 전체), 명함은 공개 명함과 본인이 등록한 명함만 조회한다.
     */
    private void applyListScope(AddressBookUserVO adbkUserVO) {
        LoginVO loginVO = EgovAuthorizationHelper.assertLoginUser();
        String orgnztId = loginVO.getOrgnztId();
        adbkUserVO.setAdminAt(EgovAuthorizationHelper.isAdmin() ? "Y" : "N");
        adbkUserVO.setUniqId(loginVO.getUniqId());
        adbkUserVO.setOrgnztId(orgnztId == null || orgnztId.trim().isEmpty() ? null : orgnztId);
    }

    /**
     * 2026.12.10 ID 로 구성원을 불러올 때 쓰는 조회 범위. 목록(applyListScope)과 같은 기준이다.
     * 본인 주소록에 이미 저장된 구성원은 범위와 관계없이 다시 불러올 수 있도록 savedIds 에 담는다.
     */
    private Map<String, Object> memberScope(AddressBookVO adbkVO) {
        LoginVO loginVO = EgovAuthorizationHelper.assertLoginUser();
        String orgnztId = loginVO.getOrgnztId();

        Map<String, Object> scope = new HashMap<>();
        scope.put("adminAt", EgovAuthorizationHelper.isAdmin() ? "Y" : "N");
        scope.put("cardAllAt", "N");
        scope.put("uniqId", loginVO.getUniqId());
        scope.put("orgnztId", orgnztId == null || orgnztId.trim().isEmpty() ? null : orgnztId);

        Set<String> savedIds = new HashSet<>();
        if (adbkVO != null && !EgovStringUtil.isNullToString(adbkVO.getAdbkId()).isEmpty()) {
            AddressBookVO saved = adbkService.selectAdressBook(adbkVO);
            if (saved != null && EgovAuthorizationHelper.isOwnerById(saved.getWrterId())) {
                for (AddressBookUser member : saved.getAdbkMan()) {
                    savedIds.add(EgovStringUtil.isNullToString(member.getEmplyrId()).trim());
                    savedIds.add(EgovStringUtil.isNullToString(member.getNcrdId()).trim());
                }
                savedIds.remove("");
            }
        }
        scope.put(SAVED_IDS, savedIds);
        return scope;
    }

    private static final String SAVED_IDS = "savedIds";

    /** 조회 범위 안의 구성원만 돌려준다. 범위 밖이거나 없는 ID 는 null. */
    private AddressBookUser findSelectableMember(String id, Map<String, Object> memberScope) {
        Map<String, Object> scope = new HashMap<>(memberScope);
        Object savedIds = scope.remove(SAVED_IDS);
        if (savedIds instanceof Set && ((Set<?>) savedIds).contains(id)) {
            scope.put("adminAt", "Y");
            scope.put("cardAllAt", "Y");
        }
        return adbkService.selectAdbkUser(id, scope);
    }

}
