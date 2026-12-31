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
import egovframework.com.uss.umt.service.EgovMberManageService;
import egovframework.com.uss.umt.service.MberManageVO;
import egovframework.com.uss.umt.service.MberManageInsertVO;
import egovframework.com.uss.umt.service.PasswordManageVO;
import egovframework.com.uss.umt.service.MberPasswordManageVO;
import egovframework.com.uss.umt.service.StplatVO;
import egovframework.com.uss.umt.service.UserDefaultVO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import egovframework.com.utl.sim.service.EgovFileScrty;
import jakarta.annotation.Resource;
import jakarta.validation.Valid;
import jakarta.servlet.http.HttpServletRequest;

/**
 * 일반회원관련 요청을 비즈니스 클래스로 전달하고 처리된결과를 해당 웹 화면으로 전달하는 Controller를 정의한다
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
 *   2021.05.30  정진오          디지털원패스 정보 조회
 *   2022.07.13  김해준          디지털원패스 정보 조회 null 판별 수정
 *   2025.08.28  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-LocalVariableNamingConventions(final이 아닌 변수는 밑줄을 포함할 수 없음)
 *
 *      </pre>
 */
@Controller
public class EgovMberManageController {

	/** mberManageService */
	@Resource(name = "mberManageService")
	private EgovMberManageService mberManageService;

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
	 * 일반회원목록을 조회한다. (pageing)
	 *
	 * @param userSearchVO 검색조건정보
	 * @param model        화면모델
	 * @return uss/umt/EgovMberManage
	 * @throws Exception
	 */
	@IncludedInfo(name = "일반회원관리", order = 470, gid = 50)
	@RequestMapping(value = "/uss/umt/EgovMberManage.do")
	public String selectMberList(@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO, ModelMap model)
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

		List<MberManageVO> resultList = mberManageService.selectMberList(userSearchVO);
		model.addAttribute("resultList", resultList);

		int totCnt = mberManageService.selectMberListTotCnt(userSearchVO);
		paginationInfo.setTotalRecordCount(totCnt);
		model.addAttribute("paginationInfo", paginationInfo);

		// 일반회원 상태코드를 코드정보로부터 조회
		ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();
		comDefaultCodeVO.setCodeId("COM013");
		List<CmmnDetailCode> mberSttusResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		model.addAttribute("entrprsMberSttus_result", mberSttusResult);// 기업회원상태코드목록

		return "egovframework/com/uss/umt/EgovMberManage";
	}

	/**
	 * 일반회원등록화면으로 이동한다.
	 *
	 * @param userSearchVO        검색조건정보
	 * @param mberManageInsertVO  일반회원초기화정보
	 * @param model               화면모델
	 * @return uss/umt/EgovMberInsert
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovMberInsertView.do")
	@RequireAdmin
	public String insertMberView(@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO,
			@ModelAttribute("mberManageVO") MberManageInsertVO mberManageInsertVO, Model model) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();

		// 패스워드힌트목록을 코드정보로부터 조회
		comDefaultCodeVO.setCodeId("COM022");
		List<CmmnDetailCode> passwordHintResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		// 성별구분코드를 코드정보로부터 조회
		comDefaultCodeVO.setCodeId("COM014");
		List<CmmnDetailCode> sexdstnCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		// 사용자상태코드를 코드정보로부터 조회
		comDefaultCodeVO.setCodeId("COM013");
		List<CmmnDetailCode> mberSttusResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		// 그룹정보를 조회 - GROUP_ID정보
		comDefaultCodeVO.setTableNm("COMTNORGNZTINFO");
		List<CmmnDetailCode> groupIdResult = cmmUseService.selectGroupIdDetail(comDefaultCodeVO);

		model.addAttribute("passwordHint_result", passwordHintResult); // 패스워트힌트목록
		model.addAttribute("sexdstnCode_result", sexdstnCodeResult); // 성별구분코드목록
		model.addAttribute("mberSttus_result", mberSttusResult); // 사용자상태코드목록
		model.addAttribute("groupId_result", groupIdResult); // 그룹정보 목록

		return "egovframework/com/uss/umt/EgovMberInsert";
	}

	/**
	 * 일반회원등록처리후 목록화면으로 이동한다.
	 *
	 * @param mberManageInsertVO  일반회원등록정보 (비밀번호 검증 포함)
	 * @param bindingResult       입력값검증용 bindingResult
	 * @param model               화면모델
	 * @return forward:/uss/umt/EgovMberManage.do
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovMberInsert.do")
	@RequireAdmin
	public String insertMber(@Valid @ModelAttribute("mberManageVO") MberManageInsertVO mberManageInsertVO, 
			BindingResult bindingResult,
			Model model) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 아이디 중복은 화면 스크립트가 아니라 서버에서 다시 확인한다(세 유형 전체).
		if (!bindingResult.hasErrors() && mberManageService.isUserIdInUse(mberManageInsertVO.getMberId())) {
			bindingResult.rejectValue("mberId", "fail.user.idDuplicate", "이미 사용 중인 아이디입니다.");
		}

		if (bindingResult.hasErrors()) {

			ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();

			// 패스워드힌트목록을 코드정보로부터 조회
			comDefaultCodeVO.setCodeId("COM022");
			List<CmmnDetailCode> passwordHintResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
			// 성별구분코드를 코드정보로부터 조회
			comDefaultCodeVO.setCodeId("COM014");
			List<CmmnDetailCode> sexdstnCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
			// 사용자상태코드를 코드정보로부터 조회
			comDefaultCodeVO.setCodeId("COM013");
			List<CmmnDetailCode> mberSttusResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
			// 그룹정보를 조회 - GROUP_ID정보
			comDefaultCodeVO.setTableNm("COMTNORGNZTINFO");
			List<CmmnDetailCode> groupIdResult = cmmUseService.selectGroupIdDetail(comDefaultCodeVO);

			model.addAttribute("passwordHint_result", passwordHintResult); // 패스워트힌트목록
			model.addAttribute("sexdstnCode_result", sexdstnCodeResult); // 성별구분코드목록
			model.addAttribute("mberSttus_result", mberSttusResult); // 사용자상태코드목록
			model.addAttribute("groupId_result", groupIdResult); // 그룹정보 목록

			return "egovframework/com/uss/umt/EgovMberInsert";
		} else {
			if ("".equals(mberManageInsertVO.getGroupId())) {// KISA 보안약점 조치 (2018-10-29, 윤창원)
				mberManageInsertVO.setGroupId(null);
			}
			// 같은 아이디의 동시 등록이 중복 확인을 함께 통과하지 못하게 한다.
			java.util.concurrent.locks.Lock userIdLock = egovframework.com.uss.umt.service.EgovUserIdLock.acquire(mberManageInsertVO.getMberId());
			try {
				mberManageService.insertMber(mberManageInsertVO);
			} finally {
				userIdLock.unlock();
			}
			// Exception 없이 진행시 등록 성공메시지
			model.addAttribute("resultMsg", "success.common.insert");
		}
		return "forward:/uss/umt/EgovMberManage.do";
	}

	/**
	 * 일반회원정보 수정을 위해 일반회원정보를 상세조회한다.
	 *
	 * @param mberId       상세조회대상 일반회원아이디
	 * @param userSearchVO 검색조건
	 * @param model        화면모델
	 * @return uss/umt/EgovMberSelectUpdt
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovMberSelectUpdtView.do")
	public String updateMberView(@RequestParam("selectedId") String mberId,
			@ModelAttribute("searchVO") UserDefaultVO userSearchVO, HttpServletRequest request, Model model)
			throws Exception {
		mberId = decryptSelectedId(mberId);
		if (mberId == null) {
			model.addAttribute("resultMsg", "fail.common.select");
			return "forward:/uss/umt/EgovMberManage.do";
		}

		if (!EgovAuthorizationHelper.isAdminOrOwner(mberId)) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		// 삭제·잠금해제 버튼은 관리자에게만 보여준다(화면 표시용)
		model.addAttribute("isAdmin", EgovAuthorizationHelper.isAdmin());

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		ComDefaultCodeVO vo = new ComDefaultCodeVO();

		// 패스워드힌트목록을 코드정보로부터 조회
		vo.setCodeId("COM022");
		List<CmmnDetailCode> passwordHintResult = cmmUseService.selectCmmCodeDetail(vo);

		// 성별구분코드를 코드정보로부터 조회
		vo.setCodeId("COM014");
		List<CmmnDetailCode> sexdstnCodeResult = cmmUseService.selectCmmCodeDetail(vo);

		// 사용자상태코드를 코드정보로부터 조회
		vo.setCodeId("COM013");
		List<CmmnDetailCode> mberSttusResult = cmmUseService.selectCmmCodeDetail(vo);

		// 그룹정보를 조회 - GROUP_ID정보
		vo.setTableNm("COMTNORGNZTINFO");
		List<CmmnDetailCode> groupIdResult = cmmUseService.selectGroupIdDetail(vo);

		model.addAttribute("passwordHint_result", passwordHintResult); // 패스워트힌트목록
		model.addAttribute("sexdstnCode_result", sexdstnCodeResult); // 성별구분코드목록
		model.addAttribute("mberSttus_result", mberSttusResult); // 사용자상태코드목록
		model.addAttribute("groupId_result", groupIdResult); // 그룹정보 목록

		MberManageVO mberManageVO = mberManageService.selectMber(mberId);
		model.addAttribute("mberManageVO", mberManageVO);
		model.addAttribute("userSearchVO", userSearchVO);

		// 2021.05.30, 정진오, 디지털원패스 정보 조회
		LoginVO loginVO = (LoginVO) request.getSession().getAttribute("loginVO");
		String onepassUserId = loginVO.getUniqId();
		String onepassUserkey = loginVO.getOnepassUserkey();
		String onepassIntfToken = loginVO.getOnepassIntfToken();
		if (mberId.equals(onepassUserId)) {
			model.addAttribute("onepassUserkey", onepassUserkey); // 디지털원패스 사용자키
			model.addAttribute("onepassIntfToken", onepassIntfToken); // 디지털원패스 사용자세션값
		} else {
			model.addAttribute("onepassUserkey", "");
			model.addAttribute("onepassIntfToken", "");
		}

		return "egovframework/com/uss/umt/EgovMberSelectUpdt";
	}

	/**
	 * 로그인인증제한 해제
	 *
	 * @param mberManageVO 일반회원등록정보
	 * @param model        화면모델
	 * @return uss/umt/EgovMberSelectUpdtView.do
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/umt/EgovMberLockIncorrect.do", method = RequestMethod.POST)
	@RequireAdmin
	public String updateLockIncorrect(MberManageVO mberManageVO, Model model) throws Exception {
		// 2026.07.13 KISA 보안취약점 조치 - 계정 잠금해제는 관리자만
		EgovAuthorizationHelper.assertAdmin();


		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		mberManageService.updateLockIncorrect(mberManageVO);

		return "forward:/uss/umt/EgovMberSelectUpdtView.do";
	}

	/**
	 * 일반회원정보 수정후 목록조회 화면으로 이동한다.
	 *
	 * @param mberManageVO  일반회원수정정보
	 * @param bindingResult 입력값검증용 bindingResult
	 * @param model         화면모델
	 * @return forward:/uss/umt/EgovMberManage.do
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovMberSelectUpdt.do")
	public String updateMber(@Valid @ModelAttribute("mberManageVO") MberManageVO mberManageVO, BindingResult bindingResult,
			Model model) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		MberManageVO currentMber = mberManageService.selectMber(mberManageVO.getUniqId());
		if (currentMber == null) {
			model.addAttribute("resultMsg", "fail.common.select");
			return "forward:/uss/umt/EgovMberManage.do";
		}

		if (!EgovAuthorizationHelper.isAdminOrOwner(currentMber.getUniqId())) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		// 본인이 수정하는 경우(관리자 아님) 권한과 관련된 항목은 기존 저장값으로 고정한다.
		if (!EgovAuthorizationHelper.isAdmin()) {
			mberManageVO.setMberId(currentMber.getMberId());
			mberManageVO.setGroupId(currentMber.getGroupId());
			mberManageVO.setMberSttus(currentMber.getMberSttus());
		}

		// 회원정보 수정으로는 아이디를 바꿀 수 없다. 아이디는 항상 기존 저장값으로 고정한다.
		mberManageVO.setMberId(currentMber.getMberId());

		if (bindingResult.hasErrors()) {
			String resultMsgCode = bindingResult.getAllErrors().get(0).getCode();
			model.addAttribute("resultMsg", resultMsgCode);
			return "forward:/uss/umt/EgovMberManage.do";
		} else {
			if ("".equals(mberManageVO.getGroupId())) {// KISA 보안약점 조치 (2018-10-29, 윤창원)
				mberManageVO.setGroupId(null);
			}
			mberManageService.updateMber(mberManageVO);
			// Exception 없이 진행시 수정성공메시지
			model.addAttribute("resultMsg", "success.common.update");
			return "forward:/uss/umt/EgovMberManage.do";
		}
	}

	/**
	 * 일반회원정보삭제후 목록조회 화면으로 이동한다.
	 *
	 * @param checkedIdForDel 삭제대상 아이디 정보
	 * @param userSearchVO    검색조건정보
	 * @param model           화면모델
	 * @return forward:/uss/umt/EgovMberManage.do
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovMberDelete.do")
	@RequireAdmin
	public String deleteMber(@RequestParam("checkedIdForDel") String checkedIdForDel,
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
			mberManageService.deleteMber(checkedIdForDel);
			egovDeletedMemberSessions.expire(checkedIdForDel);
			egovAuthorityReloader.reload();
			model.addAttribute("resultMsg", "success.common.delete");
		}

		return "forward:/uss/umt/EgovMberManage.do";
	}

	/**
	 * 탈퇴 처리 기능에 대한 예시.
	 *
	 * @deprecated 이 경로를 부르는 화면이 없고, 삭제 함수가 요구하는 회원 구분(예: {@code USR01:})을 붙이지 않아 아무것도 지우지 않은 채 성공 메시지를 낸다. 회원 삭제는 관리자 회원관리의 삭제 기능을 쓴다. 삭제 예정.
	 */
	@Deprecated(forRemoval = true)
	// 221114 김혜준 2022 시큐어코딩 조치
	@RequestMapping(value = "/uss/umt/EgovMberWithdraw.do", method = RequestMethod.POST)
	@RequireAdmin
	public String withdrawMber(Model model) throws Exception {

		LoginVO user = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

		if (!isAuthenticated) {
			model.addAttribute("resultMsg", "fail.common.delete");

			return "redirect:/";
		}

		mberManageService.deleteMber(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
		// Exception 없이 진행시 삭제성공메시지
		model.addAttribute("resultMsg", "success.common.delete");

		return "redirect:/";
	}

	/**
	 * 일반회원가입신청 등록화면으로 이동한다.
	 *
	 * @param userSearchVO        검색조건
	 * @param mberManageInsertVO  일반회원가입신청정보
	 * @param commandMap          파라메터전달용 commandMap
	 * @param model               화면모델
	 * @return uss/umt/EgovMberSbscrb
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/umt/EgovMberSbscrbView.do", method = RequestMethod.POST)
	public String sbscrbMberView(@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO,
			@ModelAttribute("mberManageVO") MberManageInsertVO mberManageInsertVO, @RequestParam Map<String, Object> commandMap,
			Model model) throws Exception {

		addSbscrbCodeListToModel(model);

		if (!"".equals(commandMap.get("realname"))) {
			model.addAttribute("mberNm", commandMap.get("realname")); // 실명인증된 이름 - 주민번호 인증
			model.addAttribute("ihidnum", commandMap.get("ihidnum")); // 실명인증된 주민등록번호 - 주민번호 인증
		}
		if (!"".equals(commandMap.get("realName"))) {
			model.addAttribute("mberNm", commandMap.get("realName")); // 실명인증된 이름 - ipin인증
		}

		mberManageInsertVO.setMberSttus("DEFAULT");

		return "egovframework/com/uss/umt/EgovMberSbscrb";
	}

	/**
	 * 일반회원가입신청등록처리후로그인화면으로 이동한다.
	 *
	 * @param mberManageInsertVO 일반회원가입신청정보 (비밀번호 검증 포함)
	 * @param bindingResult      입력값검증용 bindingResult
	 * @param model              화면모델
	 * @return forward:/uat/uia/egovLoginUsr.do
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/umt/EgovMberSbscrb.do", method = RequestMethod.POST)
	public String sbscrbMber(@Valid @ModelAttribute("mberManageVO") MberManageInsertVO mberManageInsertVO,
			BindingResult bindingResult, Model model) throws Exception {

		// 검증 오류 처리
		//아이디 중복은 화면 스크립트가 아니라 서버에서 다시 확인한다(세 유형 전체).
		if (!bindingResult.hasErrors() && mberManageService.isUserIdInUse(mberManageInsertVO.getMberId())) {
			bindingResult.rejectValue("mberId", "fail.user.idDuplicate", "이미 사용 중인 아이디입니다.");
		}

		if (bindingResult.hasErrors()) {
			addSbscrbCodeListToModel(model);
			return "egovframework/com/uss/umt/EgovMberSbscrb";
		}

		// 가입상태 초기화
		mberManageInsertVO.setMberSttus("A");
		// 그룹정보 초기화
		// mberManageInsertVO.setGroupId("1");
		// 일반회원가입신청 등록시 일반회원등록기능을 사용하여 등록한다.
		// 같은 아이디의 동시 등록이 중복 확인을 함께 통과하지 못하게 한다.
		java.util.concurrent.locks.Lock userIdLock = egovframework.com.uss.umt.service.EgovUserIdLock.acquire(mberManageInsertVO.getMberId());
		try {
			mberManageService.insertMber(mberManageInsertVO);
		} finally {
			userIdLock.unlock();
		}
		return "forward:/uat/uia/egovLoginUsr.do";
	}

	/**
	 * 일반회원 약관확인
	 *
	 * @param model 화면모델
	 * @return uss/umt/EgovStplatCnfirm
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovStplatCnfirmMber.do")
	public String sbscrbEntrprsMber(Model model) throws Exception {

		// 미인증 사용자에 대한 보안처리
		// Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		// if (!isAuthenticated) {
		// return "index";
		// }

		// 일반회원용 약관 아이디 설정
		String stplatId = "STPLAT_0000000000001";
		// 회원가입유형 설정-일반회원
		String sbscrbTy = "USR01";
		// 약관정보 조회
		List<StplatVO> stplatList = mberManageService.selectStplat(stplatId);
		model.addAttribute("stplatList", stplatList); // 약관정보 포함
		model.addAttribute("sbscrbTy", sbscrbTy); // 회원가입유형 포함

		return "egovframework/com/uss/umt/EgovStplatCnfirm";
	}

	/**
	 * 일반회원 암호 수정처리 후 화면 이동
	 * 
	 * @param model                   화면모델
	 * @param commandMap              파라메터전달용 commandMap
	 * @param userSearchVO            검색조건
	 * @param mberPasswordManageVO    비밀번호 변경정보
	 * @param bindingResult           입력값검증용 bindingResult
	 * @return uss/umt/EgovMberPasswordUpdt
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovMberPasswordUpdt.do")
	public String updatePassword(ModelMap model, @RequestParam Map<String, Object> commandMap,
			@ModelAttribute("userSearchVO") UserDefaultVO userSearchVO,
			@Valid @ModelAttribute("mberPasswordManageVO") MberPasswordManageVO mberPasswordManageVO,
			BindingResult bindingResult) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 비밀번호 변경은 관리자 또는 본인(로그인 사용자의 uniqId 와 일치)만 할 수 있다
		if (!EgovAuthorizationHelper.isAdminOrOwner(mberPasswordManageVO.getUniqId())) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		if (bindingResult.hasErrors()) {
			// Validation 오류 시에도 사용자 정보 유지
			return "egovframework/com/uss/umt/EgovMberPasswordUpdt";
		}

		boolean isCorrectPassword = false;
		MberPasswordManageVO resultVO = new MberPasswordManageVO();

		String resultMsg = "";
		// 전송된 아이디는 쓰지 않는다. 아이디는 항상 기존 저장값으로 고정한다.
		MberManageVO storedMber = mberManageService.selectMber(mberPasswordManageVO.getUniqId());
		if (storedMber == null) {
			model.addAttribute("resultMsg", "fail.common.select");
			return "egovframework/com/uss/umt/EgovMberPasswordUpdt";
		}
		mberPasswordManageVO.setMberId(storedMber.getMberId());

		resultVO = mberManageService.selectPassword(mberPasswordManageVO);
		// 패스워드 암호화
		String encryptPass = EgovFileScrty.encryptPassword(mberPasswordManageVO.getOldPassword(), mberPasswordManageVO.getMberId());
		if (encryptPass.equals(resultVO.getMberPassword())) {
			if (mberPasswordManageVO.getPassword().equals(mberPasswordManageVO.getPassword2())) {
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
			mberPasswordManageVO.setMberPassword(
					EgovFileScrty.encryptPassword(mberPasswordManageVO.getPassword(), mberPasswordManageVO.getMberId()));
			mberManageService.updatePassword(mberPasswordManageVO);
			resultMsg = "success.common.update";
			clearUmtPasswordFields(mberPasswordManageVO);
		}

		model.addAttribute("resultMsg", resultMsg);

		return "egovframework/com/uss/umt/EgovMberPasswordUpdt";
	}

	/**
	 * 일반회원 암호 수정 화면 이동
	 *
	 * @param model        화면모델
	 * @param commandMap   파라메터전달용 commandMap
	 * @param userSearchVO 검색조건
	 * @param mberManageVO 일반회원수정정보(비밀번호)
	 * @return uss/umt/EgovMberPasswordUpdt
	 * @throws Exception
	 */
	@PostMapping("/uss/umt/EgovMberPasswordUpdtView.do")
	public String updatePasswordView(ModelMap model, @RequestParam Map<String, Object> commandMap,
			@ModelAttribute("searchVO") UserDefaultVO userSearchVO,
			@ModelAttribute("mberPasswordManageVO") MberPasswordManageVO mberPasswordManageVO) throws Exception {

		// 미인증 사용자에 대한 보안처리
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();
		if (!isAuthenticated) {
			return "index";
		}

		// 비밀번호 변경은 관리자 또는 본인(로그인 사용자의 uniqId 와 일치)만 할 수 있다
		if (!EgovAuthorizationHelper.isAdminOrOwner(mberPasswordManageVO.getUniqId())) {
			return "egovframework/com/cmm/error/accessDenied";
		}

		String userTyForPassword = (String) commandMap.get("userTyForPassword");
		mberPasswordManageVO.setUserTy(userTyForPassword);
		clearUmtPasswordFields(mberPasswordManageVO);

		// 명시적으로 model에 추가 (JSP에서 접근 가능하도록)
		model.addAttribute("mberPasswordManageVO", mberPasswordManageVO);
		model.addAttribute("userSearchVO", userSearchVO);

		return "egovframework/com/uss/umt/EgovMberPasswordUpdt";
	}

	/**
	 * 2026.11.25 KVE-2026-3294 조치 - 목록 범위를 정한다. 관리자는 전체, 일반회원 본인은 자기 한 건만 조회한다.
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
		if (loginVO == null || uniqId.isEmpty() || !"GNR".equals(loginVO.getUserSe())) {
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

	/** 상세/전환 시 바인딩된 더미·노출 방지: 비밀번호 입력 3필드 초기화 */
	private static void clearUmtPasswordFields(PasswordManageVO vo) {
		vo.setOldPassword("");
		vo.setPassword("");
		vo.setPassword2("");
	}

	/**
	 * 일반회원가입신청 화면이 사용하는 코드목록을 화면모델에 담는다.
	 *
	 * @param model 화면모델
	 * @throws Exception
	 */
	private void addSbscrbCodeListToModel(Model model) throws Exception {
		ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();

		// 패스워드힌트목록을 코드정보로부터 조회
		comDefaultCodeVO.setCodeId("COM022");
		List<CmmnDetailCode> passwordHintResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		// 성별구분코드를 코드정보로부터 조회
		comDefaultCodeVO.setCodeId("COM014");
		List<CmmnDetailCode> sexdstnCodeResult = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);

		model.addAttribute("passwordHint_result", passwordHintResult); // 패스워트힌트목록
		model.addAttribute("sexdstnCode_result", sexdstnCodeResult); // 성별구분코드목록
	}

}