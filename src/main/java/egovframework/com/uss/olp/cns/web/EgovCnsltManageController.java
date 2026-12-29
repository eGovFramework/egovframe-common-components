package egovframework.com.uss.olp.cns.web;

import egovframework.com.cmm.annotation.RequireAdmin;

import java.util.List;
import java.util.Objects;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.psl.dataaccess.util.EgovMap;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.multipart.MultipartHttpServletRequest;
import org.springframework.beans.factory.annotation.Autowired;
import org.springmodules.validation.commons.DefaultBeanValidator;

import egovframework.com.cmm.ComDefaultCodeVO;
import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.service.CmmnDetailCode;
import egovframework.com.cmm.service.EgovCmmUseService;
import egovframework.com.cmm.service.EgovFileMngService;
import egovframework.com.cmm.service.EgovFileMngUtil;
import egovframework.com.cmm.service.FileVO;
import egovframework.com.cmm.util.EgovAttachmentGrants;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uss.olp.cns.service.CnsltManageDefaultVO;
import egovframework.com.uss.olp.cns.service.CnsltManageVO;
import egovframework.com.uss.olp.cns.service.EgovCnsltManageService;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import egovframework.com.utl.sim.service.EgovFileScrty;
import javax.annotation.Resource;
import javax.servlet.http.HttpServletRequest;

/**
 * 상담내용을 처리하는 컨트롤러 클래스
 * 
 * @author 공통서비스 개발팀 박정규
 * @since 2009.04.01
 * @version 1.0
 * @see
 *
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.04.01  박정규          최초 생성
 *   2011.08.26  정진오          IncludedInfo annotation 추가
 *   2025.08.22  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-LocalVariableNamingConventions(final이 아닌 변수는 밑줄을 포함할 수 없음)
 *   2025.08.22  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-UnnecessarySemicolon(필요없는 ; 문장 존재)
 *
 *      </pre>
 */
@Controller
public class EgovCnsltManageController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

	private static final Logger LOGGER = LoggerFactory.getLogger(EgovCnsltManageController.class);

	@Resource(name = "CnsltManageService")
	private EgovCnsltManageService cnsltManageService;

	/** EgovPropertyService */
	@Resource(name = "propertiesService")
	protected EgovPropertyService propertiesService;

	@Resource(name = "EgovCmmUseService")
	private EgovCmmUseService cmmUseService;

	// 첨부파일 관련
	@Resource(name = "EgovFileMngService")
	private EgovFileMngService fileMngService;

	@Resource(name = "EgovFileMngUtil")
	private EgovFileMngUtil fileUtil;

	/** EgovMessageSource */
	@Resource(name = "egovMessageSource")
	EgovMessageSource egovMessageSource;

	/**
	 * 개별 배포시 메인메뉴를 조회한다.
	 * 
	 * @param model
	 * @return "/uss/sam/cpy/"
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/olp/cns/EgovMain.do")
	@RequireAdmin
	public String egovMain(ModelMap model) throws Exception {
		return "egovframework/com/uss/olp/cns/EgovMain";
	}

	/**
	 * 메뉴를 조회한다.
	 * 
	 * @param model
	 * @return "/uss/sam/cpy/EgovLeft"
	 * @throws Exception
	 */
	@RequestMapping(value = "/uss/olp/cns/EgovLeft.do")
	@RequireAdmin
	public String egovLeft(ModelMap model) throws Exception {
		return "egovframework/com/uss/olp/cns/EgovLeft";
	}

	/**
	 * 상담정보 목록을 조회한다. (pageing)
	 * 
	 * @param searchVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltListInqire"
	 * @throws Exception
	 */
	@IncludedInfo(name = "상담관리", order = 580, gid = 50)
	@RequestMapping("/uss/olp/cns/CnsltListInqire.do")
	public String selectCnsltList(@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, ModelMap model)
			throws Exception {

		/** EgovPropertyService.SiteList */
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

		List<EgovMap> resultList = cnsltManageService.selectCnsltList(searchVO);
		model.addAttribute("resultList", resultList);

		// 인증여부 체크
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

		// isAuthenticated = false;

		if (!isAuthenticated) {

			model.addAttribute("certificationAt", "N");

		} else {

			model.addAttribute("certificationAt", "Y");

		}

		int totCnt = cnsltManageService.selectCnsltListTotCnt(searchVO);
		paginationInfo.setTotalRecordCount(totCnt);
		model.addAttribute("paginationInfo", paginationInfo);

		return "egovframework/com/uss/olp/cns/EgovCnsltListInqire";
	}

	/**
	 * 상담정보 목록에 대한 상세정보를 조회한다.
	 * 
	 * @param passwordConfirmAt
	 * @param cnsltManageVO
	 * @param searchVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltDetailInqire"
	 * @throws Exception
	 */
	@SuppressWarnings("deprecation")
	@PostMapping("/uss/olp/cns/CnsltDetailInqire.do")
	@RequireAdmin
	public String selectCnsltListDetail(@RequestParam("passwordConfirmAt") String passwordConfirmAt,
			CnsltManageVO cnsltManageVO, @ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, ModelMap model)
			throws Exception {

		CnsltManageVO vo = cnsltManageService.selectCnsltListDetail(cnsltManageVO);

		// 비공개(othbcAt='N') 상담은 작성자 본인이거나, 사용자가 제출한 작성비밀번호가 저장값과 일치할 때만 열람 가능
		// (passwordConfirmAt은 클라이언트가 임의로 조작 가능한 값이므로 인가 판단에 신뢰하지 않는다)
		if ("N".equals(vo.getOthbcAt())) {
			LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
			String loginUniqId = (loginVO == null || loginVO.getUniqId() == null) ? "" : loginVO.getUniqId();
			boolean isOwner = !EgovStringUtil.isEmpty(loginUniqId) && !EgovStringUtil.isEmpty(vo.getFrstRegisterId())
					&& loginUniqId.equals(vo.getFrstRegisterId());

			if (!isOwner) {
				String inputPassword = EgovStringUtil.isNullToString(cnsltManageVO.getWritngPassword());
				String encodedInput = EgovStringUtil.isEmpty(inputPassword) ? "" : EgovFileScrty.encode(inputPassword);

				if (EgovStringUtil.isEmpty(inputPassword) || vo.getWritngPassword() == null
						|| !vo.getWritngPassword().equals(encodedInput)) {
					model.addAttribute("subMsg", egovMessageSource.getMessage("cop.password.not.same.msg"));
					model.addAttribute("result", new CnsltManageVO());
					return "egovframework/com/uss/olp/cns/EgovCnsltPasswordConfirm";
				}
			}
		}

		vo.setPasswordConfirmAt(passwordConfirmAt); // 작성비밀번호 확인여부

		// 상세조회 화면(EgovCnsltDetailInqire.jsp)은 작성비밀번호를 사용하지 않으므로
		// 복호화된 값을 응답 모델에 포함하지 않는다(불필요한 개인정보 노출 방지).
		vo.setWritngPassword(null);

		model.addAttribute("result", vo);

		return "egovframework/com/uss/olp/cns/EgovCnsltDetailInqire";
	}

	/**
	 * Q&A 조회수를 수정처리 한다.
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @return "forward:/uss/olp/cns/CnsltDetailInqire.do"
	 * @throws Exception
	 */
	@PostMapping("/uss/olp/cns/CnsltInqireCoUpdt.do")
	@RequireAdmin
	public String updateCnsltInqireCo(CnsltManageVO cnsltManageVO,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO) throws Exception {

		cnsltManageService.updateCnsltInqireCo(cnsltManageVO);

		return "forward:/uss/olp/cns/CnsltDetailInqire.do";

	}

	/**
	 * 로그인이나 실명확인 처리를 한다.
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @param model
	 * @return /uss/olp/cns/EgovLoginRealnmChoice
	 * @throws Exception
	 */
	@RequestMapping("/uss/olp/cns/LoginRealnmChoice.do")
	@RequireAdmin
	public String selectLoginRealnmChoice(CnsltManageVO cnsltManageVO,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, Model model) throws Exception {

		model.addAttribute("CnsltManageVO", new CnsltManageVO());

		return "egovframework/com/uss/olp/cns/EgovCnsltLoginRealnmChoice";
	}

	/**
	 * 상담정보를 등록하기 위한 전 처리(인증체크)
	 * 
	 * @param searchVO
	 * @param cnsltManageVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltDtlsRegist"
	 * @throws Exception
	 */
	@PostMapping("/uss/olp/cns/CnsltDtlsRegistView.do")
	@RequireAdmin
	public String insertCnsltDtlsView(@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO,
			CnsltManageVO cnsltManageVO, Model model) throws Exception {

		// 인증여부 체크
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

		// isAuthenticated = false;

		if (!isAuthenticated) {

			model.addAttribute("result", cnsltManageVO);

			return "egovframework/com/uss/olp/cns/EgovCnsltDtlsRegist";

		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();

		String wrterNm = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getName()); // 사용자명
		String emailAdres = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getEmail()); // email 주소

		cnsltManageVO.setWrterNm(wrterNm); // 작성자명
		cnsltManageVO.setEmailAdres(emailAdres); // email 주소

		model.addAttribute("result", cnsltManageVO);

		return "egovframework/com/uss/olp/cns/EgovCnsltDtlsRegist";
	}

	/**
	 * 상담정보를 등록한다.
	 * 
	 * @param multiRequest
	 * @param searchVO
	 * @param cnsltManageVO
	 * @param bindingResult
	 * @param model
	 * @return "forward:/uss/olp/cns/CnsltListInqire.do"
	 * @throws Exception
	 */
	@SuppressWarnings("deprecation")
	@PostMapping("/uss/olp/cns/CnsltDtlsRegist.do")
	@RequireAdmin
	public String insertCnsltDtls(final MultipartHttpServletRequest multiRequest, // 첨부파일을 위한...
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO,
			@ModelAttribute("cnsltManageVO") CnsltManageVO cnsltManageVO, BindingResult bindingResult, ModelMap model)
			throws Exception {
		beanValidator.validate(cnsltManageVO, bindingResult);

		if (bindingResult.hasErrors()) {

			// 형제 insertCnsltDtlsView와 동일하게 재표시 폼이 참조하는 result를 담는다
			model.addAttribute("result", cnsltManageVO);

			return "egovframework/com/uss/olp/cns/EgovCnsltDtlsRegist";

		}

		// 첨부파일 관련 첨부파일ID 생성
		List<FileVO> fvoList = null;
		String atchFileId = "";

		// final Map<String, MultipartFile> files = multiRequest.getFileMap();
		final List<MultipartFile> files = multiRequest.getFiles("file_1");

		if (!files.isEmpty()) {
			fvoList = fileUtil.parseFileInf(files, "CNSLT_", 0, "", "");
			atchFileId = fileMngService.insertFileInfs(fvoList); // 파일이 생성되고나면 생성된 첨부파일 ID를 리턴한다.
		}

		// 리턴받은 첨부파일ID를 셋팅한다..
		cnsltManageVO.setAtchFileId(atchFileId); // 첨부파일 ID

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();

		String frstRegisterId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cnsltManageVO.setFrstRegisterId(frstRegisterId); // 최초등록자ID
		cnsltManageVO.setLastUpdusrId(frstRegisterId); // 최종수정자ID

		// 작성비밀번호를 암호화 하기 위해서 Get
		String writngPassword = EgovStringUtil.isNullToString(cnsltManageVO.getWritngPassword());// KISA 보안약점 조치
																									// (2018-10-29, 윤창원)

		// EgovFileScrty Util에 있는 암호화 모듈을 적용해서 암호화 한다.
		cnsltManageVO.setWritngPassword(EgovFileScrty.encode(writngPassword));

		cnsltManageService.insertCnsltDtls(cnsltManageVO);

		return "forward:/uss/olp/cns/CnsltListInqire.do";
	}

	/**
	 * 작성 비밀번호를 확인하기 위한 전 처리
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltPasswordConfirm"
	 * @throws Exception
	 */
	@RequestMapping("/uss/olp/cns/CnsltPasswordConfirmView.do")
	@RequireAdmin
	public String selectPasswordConfirmView(CnsltManageVO cnsltManageVO,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, Model model) throws Exception {

		model.addAttribute("CnsltManageVO", new CnsltManageVO());

		return "egovframework/com/uss/olp/cns/EgovCnsltPasswordConfirm";
	}

	/**
	 * 작성 비밀번호를 확인한다.
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @param model
	 * @return "forward:/uss/olp/cns/CnsltDetailInqire.do"
	 * @throws Exception
	 */
	@SuppressWarnings("deprecation")
	@PostMapping("/uss/olp/cns/CnsltPasswordConfirm.do")
	@RequireAdmin
	public String selectPasswordConfirm(CnsltManageVO cnsltManageVO,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, Model model) throws Exception {

		// 작성비밀번호를 암호화 하기 위해서 Get
		String writngPassword = EgovStringUtil.isNullToString(cnsltManageVO.getWritngPassword());// KISA 보안약점 조치
																									// (2018-10-29, 윤창원)

		// EgovFileScrty Util에 있는 암호화 모듈을 적용해서 암호화 한다.
		cnsltManageVO.setWritngPassword(EgovFileScrty.encode(writngPassword));

		int searchCnt = cnsltManageService.selectCnsltPasswordConfirmCnt(cnsltManageVO);

		if (searchCnt > 0) { // 작성 비밀번호가 일치하는 경우

			// 상담정보를 수정할 수 있는 화면으로 이동.
			return "forward:/uss/olp/cns/CnsltDtlsUpdtView.do";

		} else { // 작성비밀번호가 틀린경우

			// 작성비밀번호 확인 결과 세팅.
			// cnsltManageVO.setPasswordConfirmAt("N");

			String passwordConfirmAt = "N";

			// Q&A 상세조회 화면으로 이동.
			return "forward:/uss/olp/cns/CnsltDetailInqire.do?passwordConfirmAt=" + passwordConfirmAt;

		}

	}

	/**
	 * 상담정보를 수정하기 위한 전 처리(비밀번호 복호화)
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltDtlsUpdt"
	 * @throws Exception
	 */
	@SuppressWarnings("deprecation")
	@PostMapping("/uss/olp/cns/CnsltDtlsUpdtView.do")
	@RequireAdmin
	public String updateCnsltDtlsView(CnsltManageVO cnsltManageVO,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, ModelMap model, HttpServletRequest request) throws Exception {
		// 2026.07.13 KISA 보안취약점 조치
		LoginVO _loginVO = EgovAuthorizationHelper.assertLoginUser();


		CnsltManageVO vo = EgovAuthorizationHelper.requireTarget(cnsltManageService.selectCnsltListDetail(cnsltManageVO));
		EgovAttachmentGrants.allowDelete(request, vo.getAtchFileId());

		// 저장된 비밀번호는 수정 화면에 전달하지 않는다.
		vo.setWritngPassword(null);

		// 수정 폼에 비밀번호를 제외한 정보를 전달한다.
		model.addAttribute("cnsltManageVO", vo);

		// result에도 세팅(jstl 사용을 위해)
		model.addAttribute(selectCnsltListDetail("Y", cnsltManageVO, searchVO, model));

		return "egovframework/com/uss/olp/cns/EgovCnsltDtlsUpdt";
	}

	/**
	 * 상담정보를 수정처리한다.
	 * 
	 * @param atchFileAt
	 * @param multiRequest
	 * @param searchVO
	 * @param cnsltManageVO
	 * @param bindingResult
	 * @param model
	 * @return "forward:/uss/olp/cns/CnsltListInqire.do"
	 * @throws Exception
	 */
	@SuppressWarnings("deprecation")
	@PostMapping("/uss/olp/cns/CnsltDtlsUpdt.do")
	@RequireAdmin
	public String updateCnsltDtls(@RequestParam("atchFileAt") String atchFileAt,
			final MultipartHttpServletRequest multiRequest, @ModelAttribute("searchVO") CnsltManageDefaultVO searchVO,
			@ModelAttribute("cnsltManageVO") CnsltManageVO cnsltManageVO, BindingResult bindingResult, ModelMap model)
			throws Exception {
		beanValidator.validate(cnsltManageVO, bindingResult);

		// 오류 재표시도 첨부 목록을 보여주므로 검증을 그보다 먼저 한다.
		CnsltManageVO stored = EgovAuthorizationHelper.requireTarget(cnsltManageService.selectCnsltListDetail(cnsltManageVO));
		// 첨부 그룹은 요청값이 아니라 저장된 원본의 것만 쓴다(남의 첨부 ID 저장 → 삭제 허가 우회 차단)
		cnsltManageVO.setAtchFileId(Objects.toString(stored.getAtchFileId(), ""));

		if (bindingResult.hasErrors()) {

			// 검증 실패로 수정 폼을 다시 표시할 때 JSP가 참조하는 result(대상 식별자·첨부 등)를 표시 경로와 동일하게 복원한다.
			model.addAttribute("result", stored);
			return "egovframework/com/uss/olp/cns/EgovCnsltDtlsUpdt";

		}

		// updateCnsltDtls.do는 등록자ID를 폼으로 받지 않아 바인딩되지 않는다.
		// 수정 매퍼가 FRST_REGISTER_ID를 매번 재기록하므로, 원래 등록자 값을 그대로 보존해야
		// 다음 수정 시점에도 소유권 검증이 계속 유효하다(비워두면 다음 수정부터 관리자만 통과).
		cnsltManageVO.setFrstRegisterId(stored == null ? null : stored.getFrstRegisterId());

		// 첨부파일 관련 ID 생성 start....
		String atchFileId = cnsltManageVO.getAtchFileId();

		// final Map<String, MultipartFile> files = multiRequest.getFileMap();
		final List<MultipartFile> files = multiRequest.getFiles("file_1");

		if (!files.isEmpty()) {

			if ("N".equals(atchFileAt)) {
				List<FileVO> fvoList = fileUtil.parseFileInf(files, "CNSLT_", 0, atchFileId, "");
				atchFileId = fileMngService.insertFileInfs(fvoList);

				// 첨부파일 ID 셋팅
				cnsltManageVO.setAtchFileId(atchFileId); // 첨부파일 ID

			} else {
				FileVO fvo = new FileVO();
				fvo.setAtchFileId(atchFileId);
				int fileKeyParam = fileMngService.getMaxFileSN(fvo);
				List<FileVO> fvoList = fileUtil.parseFileInf(files, "CNSLT_", fileKeyParam, atchFileId, "");
				fileMngService.updateFileInfs(fvoList);
			}
		}
		// 첨부파일 관련 ID 생성 end...

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();

		String lastUpdusrId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cnsltManageVO.setLastUpdusrId(lastUpdusrId); // 최종수정자ID

		// 작성비밀번호를 암호화 하기 위해서 Get
		String writngPassword = EgovStringUtil.isNullToString(cnsltManageVO.getWritngPassword());// KISA 보안약점 조치
																									// (2018-10-29, 윤창원)

		// EgovFileScrty Util에 있는 암호화 모듈을 적용해서 암호화 한다.
		cnsltManageVO.setWritngPassword(EgovFileScrty.encode(writngPassword));

		cnsltManageService.updateCnsltDtls(cnsltManageVO);

		return "forward:/uss/olp/cns/CnsltListInqire.do";

	}

	/**
	 * 상담정보를 삭제처리한다.
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @return "forward:/uss/olp/cns/CnsltListInqire.do"
	 * @throws Exception
	 */
	@PostMapping("/uss/olp/cns/CnsltDtlsDelete.do")
	@RequireAdmin
	public String deleteCnsltDtls(HttpServletRequest request, CnsltManageVO cnsltManageVO,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO) throws Exception {

		CnsltManageVO vo = EgovAuthorizationHelper.requireTarget(cnsltManageService.selectCnsltListDetail(cnsltManageVO));

		// 첨부파일 삭제를 위한 ID 생성 start....
		// 삭제 폼은 atchFileId를 전송하지 않으므로, 위에서 조회한 서버 값을 그대로 쓴다.
		String atchFileId = vo.getAtchFileId();

		cnsltManageService.deleteCnsltDtls(cnsltManageVO);

		if (atchFileId != null && !atchFileId.isEmpty()) {
			// 첨부파일을 삭제하기 위한 Vo
			FileVO fvo = new FileVO();
			fvo.setAtchFileId(atchFileId);

			fileMngService.deleteAllFileInf(fvo);
		}
		// 첨부파일 삭제 End.............

		return "forward:/uss/olp/cns/CnsltListInqire.do";
	}

	/**
	 * Q&A답변정보 목록을 조회한다. (pageing)
	 * 
	 * @param searchVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltAnswerListInqire"
	 * @throws Exception
	 */
	@IncludedInfo(name = "상담답변관리", order = 581, gid = 50)
	@RequestMapping("/uss/olp/cnm/CnsltAnswerListInqire.do")
	@RequireAdmin
	public String selectCnsltAnswerList(@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, ModelMap model)
			throws Exception {

		/** EgovPropertyService.SiteList */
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

		List<EgovMap> resultList = cnsltManageService.selectCnsltAnswerList(searchVO);
		model.addAttribute("resultList", resultList);

		int totCnt = cnsltManageService.selectCnsltAnswerListTotCnt(searchVO);
		paginationInfo.setTotalRecordCount(totCnt);
		model.addAttribute("paginationInfo", paginationInfo);

		return "egovframework/com/uss/olp/cns/EgovCnsltAnswerListInqire";
	}

	/**
	 * Q&A답변정보 목록에 대한 상세정보를 조회한다.
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltAnswerDetailInqire"
	 * @throws Exception
	 */
	@PostMapping("/uss/olp/cnm/CnsltAnswerDetailInqire.do")
	@RequireAdmin
	public String selectCnsltAnswerListDetail(CnsltManageVO cnsltManageVO, 
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, ModelMap model) throws Exception {

		CnsltManageVO vo = cnsltManageService.selectCnsltListDetail(cnsltManageVO);

		model.addAttribute("result", vo);

		return "egovframework/com/uss/olp/cns/EgovCnsltAnswerDetailInqire";
	}

	/**
	 * Q&A답변정보를 수정하기 위한 전 처리(공통코드처리)
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @param model
	 * @return "/uss/olp/cns/EgovCnsltDtlsAnswerUpdt"
	 * @throws Exception
	 */
	@PostMapping("/uss/olp/cnm/CnsltDtlsAnswerUpdtView.do")
	@RequireAdmin
	public String updateCnsltDtlsAnswerView(CnsltManageVO cnsltManageVO,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, ModelMap model) throws Exception {

		// 공통코드를 가져오기 위한 Vo
		ComDefaultCodeVO comDefaultCodeVO = new ComDefaultCodeVO();
		comDefaultCodeVO.setCodeId("COM028");

		List<CmmnDetailCode> resultList = cmmUseService.selectCmmCodeDetail(comDefaultCodeVO);
		model.addAttribute("resultList", resultList);

		// 변수명은 CoC 에 따라
		model.addAttribute(selectCnsltAnswerListDetail(cnsltManageVO, searchVO, model));

		return "egovframework/com/uss/olp/cns/EgovCnsltDtlsAnswerUpdt";
	}

	/**
	 * Q&A답변정보를 수정처리한다.
	 * 
	 * @param cnsltManageVO
	 * @param searchVO
	 * @return "forward:/uss/olp/cnm/CnsltAnswerListInqire.do"
	 * @throws Exception
	 */
	@PostMapping("/uss/olp/cnm/CnsltDtlsAnswerUpdt.do")
	@RequireAdmin
	public String updateCnsltDtlsAnswer(CnsltManageVO cnsltManageVO, BindingResult bindingResult,
			@ModelAttribute("searchVO") CnsltManageDefaultVO searchVO, Model model) throws Exception {
		beanValidator.validate(cnsltManageVO, bindingResult);

		if (bindingResult.hasErrors()) {

			ComDefaultCodeVO vo = new ComDefaultCodeVO();
			vo.setCodeId("COM028");

			List<CmmnDetailCode> resultList = cmmUseService.selectCmmCodeDetail(vo);
			model.addAttribute("resultList", resultList);
			// 검증 실패로 답변 수정 폼을 다시 표시할 때 JSP가 참조하는 result(대상 식별자 등)를 표시 경로와 동일하게 복원한다.
			model.addAttribute("result", cnsltManageService.selectCnsltListDetail(cnsltManageVO));
			return "egovframework/com/uss/olp/cns/EgovCnsltDtlsAnswerUpdt";

		}
		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();

		String lastUpdusrId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cnsltManageVO.setLastUpdusrId(lastUpdusrId); // 최종수정자ID

		cnsltManageService.updateCnsltDtlsAnswer(cnsltManageVO);

		return "forward:/uss/olp/cnm/CnsltAnswerListInqire.do";

	}


}
