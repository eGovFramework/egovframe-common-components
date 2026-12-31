package egovframework.com.uss.umt.web;

import java.util.List;
import java.util.Map;

import org.apache.commons.lang3.StringUtils;
import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestMethod;
import org.springframework.web.bind.annotation.RequestParam;

import egovframework.com.cmm.ComDefaultCodeVO;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.annotation.RequireAdmin;
import egovframework.com.cmm.exception.EgovAccessDeniedException;
import egovframework.com.cmm.service.CmmnDetailCode;
import egovframework.com.cmm.service.EgovCmmUseService;
import egovframework.com.cmm.util.EgovAuthorityReloader;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovDeletedMemberSessions;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cmm.web.EgovComUtlController;
import egovframework.com.uss.umt.service.EgovEntrprsManageService;
import egovframework.com.uss.umt.service.PasswordManageVO;
import egovframework.com.uss.umt.service.EntrprsManageVO;
import egovframework.com.uss.umt.service.EntrprsManageInsertVO;
import egovframework.com.uss.umt.service.EntrprsPasswordManageVO;
import egovframework.com.uss.umt.service.StplatVO;
import egovframework.com.uss.umt.service.UserDefaultVO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import egovframework.com.utl.sim.service.EgovFileScrty;
import jakarta.annotation.Resource;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;

/**
 * 기업회원관련 요청을 비즈니스 클래스로 전달하고 처리된결과를 해당 웹 화면으로 전달하는 Controller를 정의한다
 * 
 * @author 공통서비스 개발팀 조재영
 * @since 2009.04.10
 * @version 1.0
 * @see
 *
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.04.10  조재영          최초 생성
 *   2011.08.26  정진오          IncludedInfo annotation 추가
 *   2014.12.08  이기하          암호화방식 변경(EgovFileScrty.encryptPassword)
 *   2015.06.16  조정국          수정시 유효성체크 후 에러발생 시 목록으로 이동하여 에러메시지 표시
 *   2015.06.19  조정국          미인증 사용자에 대한 보안처리 기준 수정 (!isAuthenticated)
 *   2017.07.21  장동한          로그인인증제한 작업
 *   2020.07.18  윤주호          암호 설정 규칙 강화 및 버그 수정
 *   2021.05.30  정진오          디지털원패스 정보 조회
 *   2022.07.13  김해준          디지털원패스 정보 조회 null 판별 수정
 *   2025.08.28  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-UnusedPrivateMethod(사용되지 않는 Private Method 선언을 탐지)
 *
 *      </pre>
 */
@Controller
public class EgovEntrprsManageController {

	/** entrprsManageService */
	@Resource(name = "entrprsManageService")
	private EgovEntrprsManageService entrprsManageService;

	@Resource(name = "egovAuthorityReloader")
	private EgovAuthorityReloader egovAuthorityReloader;

	@Resource(name = "egovDeletedMemberSessions")
	private EgovDeletedMemberSessions egovDeletedMemberSessions;

	/** cmmUseService */
	@Resource(name = "EgovCmmUseService")
	private EgovCmmUseService cmmUseService;

	/** EgovPropertyService */
	@Resource(name = "propertiesService")
	protected EgovPropertyService propertiesService;

	/**
	 * 기업회원목록을 조회한다. (pageing)
	 *
	 * @param userSearchVO 검색조건정보
	 * @param model        화면모델
	 * @return uss/umt/EgovEntrprsManage
	 * @throws Exception
	 */
	@IncludedInfo(name = "기업회원관리", order = 450, gid = 50)
	@RequestMapping(value = "/uss/umt/EgovEntrprsManage.do")
	public String selectEntrprsMberList(@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO, ModelMap model)
			throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 2026.11.25 KVE-2026-3294 조치 - 관리자는 전체, 그 외에는 본인 한 건
		applyListScope(userSearchVO, model);

		/** EgovPropertyService */
		userSearchVO.setPageUnit(propertiesService.getInt("pageUnit"));
		userSearchVO.setPageSize(propertiesService.getInt("pageSize"));

		/** pageing */
		PaginationInfo paginationInfo = new PaginationInfo();
		paginationInfo.setCurrentPageNo(userSearchVO.getPageIndex());
		paginationInfo.setRecordCountPerPage(userSearchVO.getPageUnit());
		paginationInfo.setPageSize(userSearchVO.getPageSize());

		userSearchVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
		userSearchVO.setLastIndex(paginationInfo.getLastRecordIndex());
		userSearchVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());

		List<EntrprsManageVO> resultList = entrprsManageService.selectEntrprsMberList(userSearchVO);
		model.addAttribute("resultList", resultList);

		int totCnt = entrprsManageService.selectEntrprsMberListTotCnt(userSearchVO);
		paginationInfo.setTotalRecordCount(totCnt);
		model.addAttribute("paginationInfo", paginationInfo);

		// 기업회원 상태코드를 코드정보로부터 조회
		ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();
		comDefaultCodeVO.setCodeId("COM013");
		List<CmmnDetailCode> entrprsMberSttusResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		model.addAttribute("entrprsMberSttus_result", entrprsMberSttusResult);

		return "egovframework/com/uss/umt/EgovEntrprsManage";
	}

	/**
	 * 기업회원 등록화면으로 이동한다.
	 *
	 * @param userSearchVO          검색조건정보
	 * @param entrprsManageInsertVO 기업회원 초기화정보
	 * @param model                 화면모델
	 * @return uss/umt/EgovEntrprsInsert
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovEntrprsInsertView.do")
	@RequireAdmin
	public String insertEntrprsMberView(@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO,
			@ModelAttribute("entrprsManageVO") EntrprsManageInsertVO entrprsManageInsertVO, Model model) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		addEntrprsCodeListToModel(model);

		return "egovframework/com/uss/umt/EgovEntrprsInsert";
	}

	/**
	 * 기업회원등록처리후 목록화면으로 이동한다.
	 *
	 * @param entrprsManageInsertVO 신규기업회원정보 (비밀번호 검증 포함)
	 * @param bindingResult         입력값검증용 bindingResult
	 * @param model                 화면모델
	 * @return forward:/uss/umt/EgovEntrprsManage.do
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovEntrprsInsert.do")
	@RequireAdmin
	public String insertEntrprsMber(
			@Valid @ModelAttribute("entrprsManageVO") EntrprsManageInsertVO entrprsManageInsertVO,
			BindingResult bindingResult,
			Model model) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 아이디 중복은 화면 스크립트가 아니라 서버에서 다시 확인한다(세 유형 전체).
		if (!bindingResult.hasErrors() && entrprsManageService.isUserIdInUse(entrprsManageInsertVO.getEntrprsmberId())) {
			bindingResult.rejectValue("entrprsmberId", "fail.user.idDuplicate", "이미 사용 중인 아이디입니다.");
		}

		if (bindingResult.hasErrors()) {
			addEntrprsCodeListToModel(model);
			return "egovframework/com/uss/umt/EgovEntrprsInsert";
		} else {
			if ("".equals(entrprsManageInsertVO.getGroupId())) {
				entrprsManageInsertVO.setGroupId(null);
			}
			// 같은 아이디의 동시 등록이 중복 확인을 함께 통과하지 못하게 한다.
			java.util.concurrent.locks.Lock userIdLock = egovframework.com.uss.umt.service.EgovUserIdLock.acquire(entrprsManageInsertVO.getEntrprsmberId());
			try {
				entrprsManageService.insertEntrprsmber(entrprsManageInsertVO);
			} finally {
				userIdLock.unlock();
			}
			model.addAttribute("resultMsg", "success.common.insert");
		}
		return "forward:/uss/umt/EgovEntrprsManage.do";
	}

	/**
	 * 기업회원정보 수정을 위해기업회원정보를 상세조회한다.
	 *
	 * @param entrprsmberId 상세조회 대상 기업회원아이디
	 * @param userSearchVO  조회조건정보
	 * @param model         화면모델
	 * @return uss/umt/EgovEntrprsSelectUpdt
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovEntrprsSelectUpdtView.do")
	public String updateEntrprsMberView(@RequestParam("selectedId") String entrprsmberId,
			@ModelAttribute("searchVO") UserDefaultVO userSearchVO, HttpServletRequest request, Model model)
			throws Exception {
		entrprsmberId = decryptSelectedId(entrprsmberId);
		if (entrprsmberId == null) {
			model.addAttribute("resultMsg", "fail.common.select");
			return "forward:/uss/umt/EgovEntrprsManage.do";
		}

		if (!EgovAuthorizationHelper.isAdminOrOwner(entrprsmberId)) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		// 삭제·잠금해제 버튼은 관리자에게만 보여준다(화면 표시용)
		model.addAttribute("isAdmin", EgovAuthorizationHelper.isAdmin());

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		addEntrprsCodeListToModel(model);

		EntrprsManageVO entrprsManageVO = entrprsManageService.selectEntrprsmber(entrprsmberId);
		model.addAttribute("entrprsManageVO", entrprsManageVO);
		model.addAttribute("userSearchVO", userSearchVO);

		// 2021.05.30, 정진오, 디지털원패스 정보 조회
		LoginVO loginVO = (LoginVO) request.getSession().getAttribute("loginVO");
		String onepassUserId = loginVO.getUniqId();
		String onepassUserkey = loginVO.getOnepassUserkey();
		String onepassIntfToken = loginVO.getOnepassIntfToken();
		if (entrprsmberId.equals(onepassUserId)) {
			model.addAttribute("onepassUserkey", onepassUserkey);
			model.addAttribute("onepassIntfToken", onepassIntfToken);
		} else {
			model.addAttribute("onepassUserkey", "");
			model.addAttribute("onepassIntfToken", "");
		}

		return "egovframework/com/uss/umt/EgovEntrprsSelectUpdt";
	}

	/**
	 * 로그인인증제한 해제
	 *
	 * @param entrprsManageVO 기업회원정보
	 * @param model           화면모델
	 * @return uss/umt/EgovEntrprsSelectUpdtView.do
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/umt/EgovEntrprsLockIncorrect.do", method = RequestMethod.POST)
	@RequireAdmin
	public String updateLockIncorrect(EntrprsManageVO entrprsManageVO, Model model) throws Exception {
		// 2026.07.13 KISA 보안취약점 조치 - 계정 잠금해제는 관리자만
		EgovAuthorizationHelper.assertAdmin();


		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		entrprsManageService.updateLockIncorrect(entrprsManageVO);

		return "forward:/uss/umt/EgovEntrprsSelectUpdtView.do";
	}

	/**
	 * 기업회원정보 수정후 목록조회 화면으로 이동한다.
	 *
	 * @param entrprsManageVO 수정할 기업회원정보
	 * @param bindingResult   입력값 검증용 bindingResult
	 * @param model           화면모델
	 * @return forward:/uss/umt/EgovEntrprsManage.do
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovEntrprsSelectUpdt.do")
	public String updateEntrprsMber(@Valid @ModelAttribute("entrprsManageVO") EntrprsManageVO entrprsManageVO,
			BindingResult bindingResult,
			Model model) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		EntrprsManageVO currentEntrprs = entrprsManageService.selectEntrprsmber(entrprsManageVO.getUniqId());
		if (currentEntrprs == null) {
			model.addAttribute("resultMsg", "fail.common.select");
			return "forward:/uss/umt/EgovEntrprsManage.do";
		}

		if (!EgovAuthorizationHelper.isAdminOrOwner(currentEntrprs.getUniqId())) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		// 본인이 수정하는 경우(관리자 아님) 권한과 관련된 항목은 기존 저장값으로 고정한다.
		if (!EgovAuthorizationHelper.isAdmin()) {
			entrprsManageVO.setEntrprsmberId(currentEntrprs.getEntrprsmberId());
			entrprsManageVO.setGroupId(currentEntrprs.getGroupId());
			entrprsManageVO.setEntrprsMberSttus(currentEntrprs.getEntrprsMberSttus());
		}

		// 회원정보 수정으로는 아이디를 바꿀 수 없다. 아이디는 항상 기존 저장값으로 고정한다.
		entrprsManageVO.setEntrprsmberId(currentEntrprs.getEntrprsmberId());

		if (bindingResult.hasErrors()) {
			String resultMsgCode = bindingResult.getAllErrors().get(0).getCode();
			model.addAttribute("resultMsg", resultMsgCode);
			return "forward:/uss/umt/EgovEntrprsManage.do";
		} else {
			if ("".equals(entrprsManageVO.getGroupId())) {
				entrprsManageVO.setGroupId(null);
			}
			entrprsManageService.updateEntrprsmber(entrprsManageVO);
			model.addAttribute("resultMsg", "success.common.update");
			return "forward:/uss/umt/EgovEntrprsManage.do";
		}
	}

	/**
	 * 기업회원정보삭제후 목록조회 화면으로 이동한다.
	 *
	 * @param checkedIdForDel 삭제대상아이디 정보
	 * @param userSearchVO    조회조건정보
	 * @param model           화면모델
	 * @return forward:/uss/umt/EgovEntrprsManage.do
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovEntrprsDelete.do")
	@RequireAdmin
	public String deleteEntrprsMber(@RequestParam("checkedIdForDel") String checkedIdForDel,
			@ModelAttribute("searchVO") UserDefaultVO userSearchVO, HttpServletRequest request, Model model)
			throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 2021.05.30, 정진오, 디지털원패스 정보 조회
		// 2022.07.13, 김해준, null 판별 수정
		LoginVO loginVO = (LoginVO) request.getSession().getAttribute("loginVO");
		String onepassUserkey = loginVO.getOnepassUserkey();
		String onepassIntfToken = loginVO.getOnepassIntfToken();
		if (StringUtils.isNotEmpty(onepassUserkey) || StringUtils.isNotEmpty(onepassIntfToken)) {
			model.addAttribute("resultMsg", "digital.onepass.delete.alert");
		} else {
			entrprsManageService.deleteEntrprsmber(checkedIdForDel);
			egovDeletedMemberSessions.expire(checkedIdForDel);
			egovAuthorityReloader.reload();
			model.addAttribute("resultMsg", "success.common.delete");
		}

		return "forward:/uss/umt/EgovEntrprsManage.do";
	}

	/**
	 * 탈퇴 처리 기능에 대한 예시.
	 *
	 * @deprecated 이 경로를 부르는 화면이 없고, 삭제 함수가 요구하는 회원 구분(예: {@code USR01:})을 붙이지 않아 아무것도 지우지 않은 채 성공 메시지를 낸다. 회원 삭제는 관리자 회원관리의 삭제 기능을 쓴다. 삭제 예정.
	 */
	@Deprecated(forRemoval = true)
	@RequestMapping(value = "/uss/umt/EgovEntrprsWithdraw.do", method = RequestMethod.POST)
	@RequireAdmin
	public String withdrawEntrprsMber(Model model) throws Exception {

		LoginVO user = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

		if (!isAuthenticated) {
			model.addAttribute("resultMsg", "fail.common.delete");
			return "redirect:/";
		}

		entrprsManageService.deleteEntrprsmber(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
		model.addAttribute("resultMsg", "success.common.delete");

		return "redirect:/";
	}

	/**
	 * 기업회원가입신청 등록화면으로 이동한다.
	 *
	 * @param userSearchVO          검색조건정보
	 * @param entrprsManageInsertVO 기업회원초기화정보
	 * @param commandMap            파라메터전송 commandMap
	 * @param model                 화면모델
	 * @return uss/umt/EgovEntrprsSbscrb
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/umt/EgovEntrprsSbscrbView.do", method = RequestMethod.POST)
	public String sbscrbEntrprsMberView(@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO,
			@ModelAttribute("entrprsManageVO") EntrprsManageInsertVO entrprsManageInsertVO,
			@RequestParam Map<String, Object> commandMap, Model model) throws Exception {

		addEntrprsSbscrbCodeListToModel(model);

		if (!"".equals(commandMap.get("realname"))) {
			model.addAttribute("applcntNm", commandMap.get("realname"));
			model.addAttribute("applcntIhidnum", commandMap.get("ihidnum"));
		}
		if (!"".equals(commandMap.get("realName"))) {
			model.addAttribute("applcntNm", commandMap.get("realName"));
		}
		entrprsManageInsertVO.setEntrprsMberSttus("DEFAULT");

		return "egovframework/com/uss/umt/EgovEntrprsSbscrb";
	}

	/**
	 * 기업회원가입신청 등록처리후 로그인화면으로 이동한다.
	 * 
	 * @param entrprsManageInsertVO 기업회원가입신청정보 (비밀번호 검증 포함)
	 * @param bindingResult         입력값검증용 bindingResult
	 * @param model                 화면모델
	 * @return forward:/uat/uia/egovLoginUsr.do
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/umt/EgovEntrprsSbscrb.do", method = RequestMethod.POST)
	public String sbscrbEntrprsMber(@Valid @ModelAttribute("entrprsManageVO") EntrprsManageInsertVO entrprsManageInsertVO,
			BindingResult bindingResult, Model model)
			throws Exception {

		// 아이디 중복은 화면 스크립트가 아니라 서버에서 다시 확인한다(세 유형 전체).
		if (!bindingResult.hasErrors() && entrprsManageService.isUserIdInUse(entrprsManageInsertVO.getEntrprsmberId())) {
			bindingResult.rejectValue("entrprsmberId", "fail.user.idDuplicate", "이미 사용 중인 아이디입니다.");
		}

		if (bindingResult.hasErrors()) {
			addEntrprsSbscrbCodeListToModel(model);
			return "egovframework/com/uss/umt/EgovEntrprsSbscrb";
		}

		entrprsManageInsertVO.setEntrprsMberSttus("A");
		// 같은 아이디의 동시 등록이 중복 확인을 함께 통과하지 못하게 한다.
		java.util.concurrent.locks.Lock userIdLock = egovframework.com.uss.umt.service.EgovUserIdLock.acquire(entrprsManageInsertVO.getEntrprsmberId());
		try {
			entrprsManageService.insertEntrprsmber(entrprsManageInsertVO);
		} finally {
			userIdLock.unlock();
		}
		return "forward:/uat/uia/egovLoginUsr.do";
	}

	/**
	 * 기업회원 약관확인 화면을 조회한다.
	 * 
	 * @param model 화면모델
	 * @return uss/umt/EgovStplatCnfirm
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovStplatCnfirmEntrprs.do")
	public String sbscrbEntrprsMber(Model model) throws Exception {

		String stplatId = "STPLAT_0000000000002";
		String sbscrbTy = "USR02";
		List<StplatVO> stplatList = entrprsManageService.selectStplat(stplatId);

		model.addAttribute("stplatList", stplatList);
		model.addAttribute("sbscrbTy", sbscrbTy);

		return "egovframework/com/uss/umt/EgovStplatCnfirm";
	}

	/**
	 * 기업회원 암호 수정처리 후 화면 이동한다.
	 * 
	 * @param model                   화면모델
	 * @param commandMap              파라메터전달용 commandMap
	 * @param userSearchVO            검색조건정보
	 * @param entrprsPasswordManageVO 기업회원수정정보
	 * @param bindingResult           입력값검증용 bindingResult
	 * @return uss/umt/EgovEntrprsPasswordUpdt
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovEntrprsPasswordUpdt.do")
	public String updatePassword(ModelMap model, @RequestParam Map<String, Object> commandMap,
			@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO,
			@Valid @ModelAttribute("entrprsPasswordManageVO") EntrprsPasswordManageVO entrprsPasswordManageVO,
			BindingResult bindingResult) throws Exception {

		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 비밀번호 변경은 관리자 또는 본인(로그인 사용자의 uniqId 와 일치)만 할 수 있다
		if (!EgovAuthorizationHelper.isAdminOrOwner(entrprsPasswordManageVO.getUniqId())) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		if (bindingResult.hasErrors()) {
			return "egovframework/com/uss/umt/EgovEntrprsPasswordUpdt";
		}

		boolean isCorrectPassword = false;
		EntrprsPasswordManageVO resultVO = new EntrprsPasswordManageVO();

		String resultMsg = "";
		// 전송된 아이디는 쓰지 않는다. 아이디는 항상 기존 저장값으로 고정한다.
		EntrprsManageVO storedEntrprs = entrprsManageService.selectEntrprsmber(entrprsPasswordManageVO.getUniqId());
		if (storedEntrprs == null) {
			model.addAttribute("resultMsg", "fail.common.select");
			return "egovframework/com/uss/umt/EgovEntrprsPasswordUpdt";
		}
		entrprsPasswordManageVO.setEntrprsmberId(storedEntrprs.getEntrprsmberId());

		resultVO = entrprsManageService.selectPassword(entrprsPasswordManageVO);
		String encryptPass = EgovFileScrty.encryptPassword(entrprsPasswordManageVO.getOldPassword(),
				entrprsPasswordManageVO.getEntrprsmberId());
		if (encryptPass.equals(resultVO.getEntrprsMberPassword())) {
			if (entrprsPasswordManageVO.getPassword().equals(entrprsPasswordManageVO.getPassword2())) {
				isCorrectPassword = true;
			} else {
				isCorrectPassword = false;
				resultMsg = "fail.user.passwordUpdate2";
			}
		} else {
			isCorrectPassword = false;
			resultMsg = "fail.user.passwordUpdate1";
		}

		if (isCorrectPassword) {
			entrprsPasswordManageVO.setEntrprsMberPassword(
					EgovFileScrty.encryptPassword(entrprsPasswordManageVO.getPassword(),
							entrprsPasswordManageVO.getEntrprsmberId()));
			entrprsManageService.updatePassword(entrprsPasswordManageVO);
			resultMsg = "success.common.update";
			clearUmtPasswordFields(entrprsPasswordManageVO);
		}

		model.addAttribute("resultMsg", resultMsg);

		return "egovframework/com/uss/umt/EgovEntrprsPasswordUpdt";
	}

	/**
	 * 기업회원암호 수정 화면 이동
	 * 
	 * @param model                   화면모델
	 * @param commandMap              파라메터전송용 commandMap
	 * @param userSearchVO            검색조건정보
	 * @param entrprsPasswordManageVO 기업회원수정정보
	 * @return uss/umt/EgovEntrprsPasswordUpdt
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovEntrprsPasswordUpdtView.do")
	public String updatePasswordView(ModelMap model, @RequestParam Map<String, Object> commandMap,
			@ModelAttribute("searchVO") UserDefaultVO userSearchVO,
			@ModelAttribute("entrprsPasswordManageVO") EntrprsPasswordManageVO entrprsPasswordManageVO) throws Exception {

		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 비밀번호 변경은 관리자 또는 본인(로그인 사용자의 uniqId 와 일치)만 할 수 있다
		if (!EgovAuthorizationHelper.isAdminOrOwner(entrprsPasswordManageVO.getUniqId())) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		String userTyForPassword = (String) commandMap.get("userTyForPassword");
		entrprsPasswordManageVO.setUserTy(userTyForPassword);
		clearUmtPasswordFields(entrprsPasswordManageVO);

		model.addAttribute("entrprsPasswordManageVO", entrprsPasswordManageVO);
		model.addAttribute("userSearchVO", userSearchVO);
		return "egovframework/com/uss/umt/EgovEntrprsPasswordUpdt";
	}

	private void addEntrprsSbscrbCodeListToModel(Model model) {
		ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();

		comDefaultCodeVO.setCodeId("COM022");
		List<CmmnDetailCode> passwordHintResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		comDefaultCodeVO.setCodeId("COM014");
		List<CmmnDetailCode> sexdstnCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		comDefaultCodeVO.setCodeId("COM026");
		List<CmmnDetailCode> entrprsSeCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		comDefaultCodeVO.setCodeId("COM027");
		List<CmmnDetailCode> indutyCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);

		model.addAttribute("passwordHint_result", passwordHintResult);
		model.addAttribute("sexdstnCode_result", sexdstnCodeResult);
		model.addAttribute("entrprsSeCode_result", entrprsSeCodeResult);
		model.addAttribute("indutyCode_result", indutyCodeResult);
	}

	private void addEntrprsCodeListToModel(Model model) throws Exception {
		ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();

		comDefaultCodeVO.setCodeId("COM022");
		List<CmmnDetailCode> passwordHintResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		comDefaultCodeVO.setCodeId("COM014");
		List<CmmnDetailCode> sexdstnCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		comDefaultCodeVO.setCodeId("COM013");
		List<CmmnDetailCode> entrprsMberSttusResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		comDefaultCodeVO.setTableNm("COMTNORGNZTINFO");
		List<CmmnDetailCode> groupIdResult = cmmUseService.selectGroupIdDetail(comDefaultCodeVO);
		comDefaultCodeVO.setCodeId("COM026");
		List<CmmnDetailCode> entrprsSeCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		comDefaultCodeVO.setCodeId("COM027");
		List<CmmnDetailCode> indutyCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);

		model.addAttribute("passwordHint_result", passwordHintResult);
		model.addAttribute("sexdstnCode_result", sexdstnCodeResult);
		model.addAttribute("entrprsMberSttus_result", entrprsMberSttusResult);
		model.addAttribute("groupId_result", groupIdResult);
		model.addAttribute("entrprsSeCode_result", entrprsSeCodeResult);
		model.addAttribute("indutyCode_result", indutyCodeResult);
	}

	/**
	 * 2026.11.25 KVE-2026-3294 조치 - 목록 범위를 정한다. 관리자는 전체, 기업회원 본인은 자기 한 건만 조회한다.
	 * 그 밖의 사용자는 거부한다. 요청으로 들어온 범위·검색 값은 서버 값으로 덮어쓴다.
	 */
	private void applyListScope(UserDefaultVO userSearchVO, ModelMap model) {
		boolean isAdmin = EgovAuthorizationHelper.isAdmin();
		model.addAttribute("isAdmin", isAdmin);
		if (isAdmin) {
			userSearchVO.setOwnerOnly("N");
			userSearchVO.setOwnerUniqId("");
			return;
		}
		Object principal = EgovUserDetailsHelper.getAuthenticatedUser();
		LoginVO loginVO = principal instanceof LoginVO ? (LoginVO) principal : null;
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		if (loginVO == null || uniqId.isEmpty() || !"ENT".equals(loginVO.getUserSe())) {
			throw new EgovAccessDeniedException("권한이 없습니다.");
		}
		userSearchVO.setOwnerOnly("Y");
		userSearchVO.setOwnerUniqId(uniqId);
		userSearchVO.setSbscrbSttus("0");
		userSearchVO.setSearchKeyword("");
		userSearchVO.setPageIndex(1);
	}

	private String decryptSelectedId(String selectedId) {
		String decryptId = EgovComUtlController.decryptId(selectedId);
		if (decryptId != null && !decryptId.startsWith("CIPHER_ID_DECRIPT_EXCEPTION")) {
			return decryptId;
		}
		return null;
	}

	private static void clearUmtPasswordFields(PasswordManageVO vo) {
		vo.setOldPassword("");
		vo.setPassword("");
		vo.setPassword2("");
	}


}