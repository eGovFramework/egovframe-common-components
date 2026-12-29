package egovframework.com.sym.ccm.zip.web;

import egovframework.com.cmm.annotation.RequireAdmin;

import java.io.InputStream;
import java.util.Arrays;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Map.Entry;

import org.apache.commons.io.FilenameUtils;
import org.apache.commons.lang.StringUtils;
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
import org.springframework.web.servlet.mvc.support.RedirectAttributes;
import org.springframework.web.util.WebUtils;
import org.springframework.beans.factory.annotation.Autowired;
import org.springmodules.validation.commons.DefaultBeanValidator;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.sym.ccm.zip.service.EgovCcmRdnmadZipManageService;
import egovframework.com.sym.ccm.zip.service.EgovCcmZipManageService;
import egovframework.com.sym.ccm.zip.service.Zip;
import egovframework.com.sym.ccm.zip.service.ZipVO;
import javax.annotation.Resource;
import javax.servlet.http.HttpServletRequest;

/**
 * 우편번호에 관한 요청을 받아 서비스 클래스로 요청을 전달하고 서비스클래스에서 처리한 결과를 웹 화면으로 전달을 위한 Controller를
 * 정의한다
 * 
 * @author 공통서비스 개발팀 이중호
 * @since 2009.04.01
 * @version 1.0
 * @see
 *
 *      <pre>
 *  == 개정이력(Modification Information) ==
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.03.20  홍길동          최초 생성
 *   2009.04.01  이중호          최초 생성
 *   2011.08.26  정진오          IncludedInfo annotation 추가
 *   2011.10.07  이기하          보안취약점 수정(파일 업로드시 엑셀파일만 가능하도록 추가)
 *   2011.11.21  이기하          도로명주소 추가(rdnmadZip)
 *   2021.02.16  신용호          WebUtils.getNativeRequest(request,MultipartHttpServletRequest.class);
 *   2022.11.11  김혜준          시큐어코딩 처리
 *   2024.10.29  권태성          등록 & 수정의 화면과 데이터를 처리하는 method 분리, validation 적용, 이전페이지 파라미터 model 추가
 *   2025.07.09  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-LocalVariableNamingConventions(final이 아닌 변수는 밑줄을 포함할 수 없음)
 *   2025.07.09  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-UselessParentheses(불필요한 괄호사용)
 *   2025.07.09  이백행          2025년 컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-CloseResource(부적절한 자원 해제)
 *
 *      </pre>
 */
@Controller
public class EgovCcmZipManageController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

	private static final Logger LOGGER = LoggerFactory.getLogger(EgovCcmZipManageController.class);

	@Resource(name = "ZipManageService")
	private EgovCcmZipManageService zipManageService;

	@Resource(name = "RdnmadZipService")
	private EgovCcmRdnmadZipManageService rdnmadZipService;

	/** EgovPropertyService */
	@Resource(name = "propertiesService")
	protected EgovPropertyService propertiesService;

	/**
	 * 우편번호 찾기 팝업 메인창을 호출한다.
	 * 
	 * @param model
	 * @return "egovframework/com/sym/ccm/zip/EgovCcmZipSearchPopup"
	 * @throws Exception
	 */
	@RequestMapping(value = "/sym/ccm/zip/EgovCcmZipSearchPopup.do")
	public String callNormalCalPopup(ModelMap model) throws Exception {
		return "egovframework/com/sym/ccm/zip/EgovCcmZipSearchPopup";
	}

	/**
	 * 우편번호 찾기 목록을 조회한다.
	 * 
	 * @param searchVO
	 * @param model
	 * @return "egovframework/com/sym/ccm/zip/EgovCcmZipSearchList"
	 * @throws Exception
	 */
	@RequestMapping(value = "/sym/ccm/zip/EgovCcmZipSearchList.do")
	public String selectZipSearchList(@ModelAttribute("searchVO") ZipVO searchVO, ModelMap model) throws Exception {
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

		String sList = "";

		if (searchVO.getSearchList() != null && !searchVO.getSearchList().isEmpty()) {
			sList = searchVO.getSearchList().substring(0, 1);
		}
		model.addAttribute("searchList", sList);

		if (!sList.equals("2")) {
			List<EgovMap> resultList = zipManageService.selectZipList(searchVO);
			model.addAttribute("resultList", resultList);

			int totCnt = zipManageService.selectZipListTotCnt(searchVO);
			paginationInfo.setTotalRecordCount(totCnt);
			model.addAttribute("paginationInfo", paginationInfo);
		} else {
			List<EgovMap> resultList = rdnmadZipService.selectZipList(searchVO);
			model.addAttribute("resultList", resultList);

			int totCnt = rdnmadZipService.selectZipListTotCnt(searchVO);
			paginationInfo.setTotalRecordCount(totCnt);
			model.addAttribute("paginationInfo", paginationInfo);
		}

		return "egovframework/com/sym/ccm/zip/EgovCcmZipSearchList";
	}

	/**
	 * 우편번호를 삭제한다.
	 * 
	 * @param loginVO
	 * @param zip
	 * @param model
	 * @return "forward:/sym/ccm/zip/EgovCcmZipList.do"
	 * @throws Exception
	 */
	@PostMapping("/sym/ccm/zip/EgovCcmZipRemove.do")
	@RequireAdmin
	public String deleteZip(@ModelAttribute("loginVO") LoginVO loginVO, Zip zip, ZipVO searchVO, ModelMap model)
			throws Exception {
		model.addAttribute("searchList", searchVO.getSearchList());
		if ("1".equals(searchVO.getSearchList())) {
			zipManageService.deleteZip(zip);
		} else {
			rdnmadZipService.deleteZip(zip);
		}
		return "forward:/sym/ccm/zip/EgovCcmZipList.do";
	}

	/**
	 * 우편번호 등록 화면
	 * 
	 * @param loginVO
	 * @param zip
	 * @param model
	 * @return "egovframework/com/sym/ccm/zip/EgovCcmZipRegist"
	 */
	@PostMapping("/sym/ccm/zip/EgovCcmZipRegistView.do")
	@RequireAdmin
	public String insertZip(@ModelAttribute("loginVO") LoginVO loginVO, @ModelAttribute("zip") Zip zip, ZipVO searchVO,
			ModelMap model) {
		model.addAttribute("searchList", searchVO.getSearchList());
		model.addAttribute("isRoadAddr", "2".equals(searchVO.getSearchList())); // true : 도로명주소등록, false : 일반주소등록
		return "egovframework/com/sym/ccm/zip/EgovCcmZipRegist";
	}

	/**
	 * 우편번호를 등록 한다.
	 * 
	 * @param loginVO
	 * @param zip
	 * @param bindingResult
	 * @param searchVO
	 * @param model
	 * @return
	 * @throws Exception
	 */
	@PostMapping("/sym/ccm/zip/EgovCcmZipRegist.do")
	@RequireAdmin
	public String insertZip(@ModelAttribute("loginVO") LoginVO loginVO, @ModelAttribute("zip") Zip zip,
			BindingResult bindingResult, ZipVO searchVO, ModelMap model, RedirectAttributes redirectAttributes) {
		beanValidator.validate(zip, bindingResult);
		model.addAttribute("searchList", searchVO.getSearchList());
		
		boolean isRoadAddr = "2".equals(searchVO.getSearchList());
		
//		if (!isRoadAddr && bindingResult.hasErrors()) {
//			model.addAttribute("errorMessage", bindingResult.getAllErrors());
//			model.addAttribute("zip", zip);
//			return "egovframework/com/sym/ccm/zip/EgovCcmZipRegist";
//		}
		
		if (bindingResult.hasErrors()) {
			model.addAttribute("errorMessage", bindingResult.getAllErrors());
			model.addAttribute("zip", zip);
			model.addAttribute("isRoadAddr", isRoadAddr);
			return "egovframework/com/sym/ccm/zip/EgovCcmZipRegist";
		}
		
		/*
		 * 2024-08-31 권태성 - 기존 코드에서 도로명주소 일 때 validate를 주석 처리해두어 주석을 유지함 else {
		 * beanValidator.validate(zip, bindingResult); if (bindingResult.hasErrors()){
		 * return "egovframework/com/sym/ccm/zip/EgovCcmZipRegist"; } }
		 */

		zip.setFrstRegisterId(loginVO.getUniqId());
		if (isRoadAddr) {
			rdnmadZipService.insertZip(zip);
		} else {
			zipManageService.insertZip(zip);
		}

		// 2026.08.25 Spring 6 이관 조치 - 목록 분기값(searchList) 명시 전달
		redirectAttributes.addAttribute("searchList", searchVO.getSearchList());
		return "redirect:/sym/ccm/zip/EgovCcmZipList.do";
	}

	/**
	 * 엑셀파일을 업로드하여 우편번호를 등록한다.
	 * 
	 * @param loginVO
	 * @param request
	 * @param commandMap
	 * @param model
	 * @return "egovframework/com/sym/ccm/zip/EgovCcmExcelZipRegist"
	 * @throws Exception
	 */
	@PostMapping("/sym/ccm/zip/EgovCcmExcelZipRegist.do")
	@RequireAdmin
	public String insertExcelZip(@ModelAttribute("loginVO") LoginVO loginVO, final HttpServletRequest request,
			@RequestParam Map<String, Object> commandMap, @ModelAttribute("searchVO") ZipVO searchVO, Model model) throws Exception {
		String[] fileExtension = { "XLS", "XLSX" };

		model.addAttribute("searchList", searchVO.getSearchList());

		String sCmd = commandMap.get("cmd") == null ? "" : (String) commandMap.get("cmd");
		if (sCmd.equals("")) {
			return "egovframework/com/sym/ccm/zip/EgovCcmExcelZipRegist";
		}

		MultipartHttpServletRequest multiRequest = WebUtils.getNativeRequest(request,
				MultipartHttpServletRequest.class);

		// 2022.01 Possible null pointer dereference due to return value of called
		// method 조치
		if (multiRequest != null) {

			final Map<String, MultipartFile> files = multiRequest.getFileMap();
			Iterator<Entry<String, MultipartFile>> itr = files.entrySet().iterator();

			while (itr.hasNext()) {
				Entry<String, MultipartFile> entry = itr.next();
				MultipartFile file = entry.getValue();
				String originalFilename = file.getOriginalFilename();
				if (StringUtils.isEmpty(originalFilename)) {
					continue;
				}
				String fileExtensionName = FilenameUtils.getExtension(originalFilename).toUpperCase();
				boolean isExist = Arrays.stream(fileExtension).anyMatch(fileExtensionName::equals);
				// 2022.11.11 시큐어코딩 처리
				if (isExist) {
					try (InputStream fis = file.getInputStream();) {
						if ("1".equals(searchVO.getSearchList())) {
							zipManageService.insertExcelZip(fis);
						} else {
							rdnmadZipService.insertExcelZip(fis);
						}
					}

				} else {
					LOGGER.info("xls, xlsx 파일 타입만 등록이 가능합니다.");
					return "egovframework/com/sym/ccm/zip/EgovCcmExcelZipRegist";
				}
			}
		}

		return "forward:/sym/ccm/zip/EgovCcmZipList.do";
	}

	/**
	 * 우편번호 상세항목을 조회한다.
	 * 
	 * @param loginVO
	 * @param zip
	 * @param model
	 * @return "egovframework/com/sym/ccm/zip/EgovCcmZipDetail"
	 * @throws Exception
	 */
	@PostMapping("/sym/ccm/zip/EgovCcmZipDetail.do")
	@RequireAdmin
	public String selectZipDetail(@ModelAttribute("loginVO") LoginVO loginVO, Zip zip, ZipVO searchVO, ModelMap model)
			throws Exception {
		if ("1".equals(searchVO.getSearchList())) {
			Zip vo = zipManageService.selectZipDetail(zip);
			model.addAttribute("result", vo);
			model.addAttribute("searchList", searchVO.getSearchList());
		} else {
			Zip vo = rdnmadZipService.selectZipDetail(zip);
			model.addAttribute("result", vo);
			model.addAttribute("searchList", searchVO.getSearchList());
		}
		model.addAttribute("searchVO", searchVO);

		return "egovframework/com/sym/ccm/zip/EgovCcmZipDetail";
	}

	/**
	 * 우편번호 목록을 조회한다.
	 * 
	 * @param loginVO
	 * @param searchVO
	 * @param model
	 * @return "egovframework/com/sym/ccm/zip/EgovCcmZipList"
	 * @throws Exception
	 */
	@IncludedInfo(name = "우편번호관리", listUrl = "/sym/ccm/zip/EgovCcmZipList.do", order = 1000, gid = 50)
	@RequestMapping(value = "/sym/ccm/zip/EgovCcmZipList.do")
	@RequireAdmin
	public String selectZipList(@ModelAttribute("loginVO") LoginVO loginVO, @ModelAttribute("searchVO") ZipVO searchVO,
			ModelMap model) throws Exception {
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

		if (!searchVO.getSearchList().equals("2")) {
			List<EgovMap> resultList = zipManageService.selectZipList(searchVO);
			model.addAttribute("resultList", resultList);

			int totCnt = zipManageService.selectZipListTotCnt(searchVO);
			paginationInfo.setTotalRecordCount(totCnt);
			model.addAttribute("paginationInfo", paginationInfo);
		} else {
			List<EgovMap> resultList = rdnmadZipService.selectZipList(searchVO);
			model.addAttribute("resultList", resultList);

			int totCnt = rdnmadZipService.selectZipListTotCnt(searchVO);
			paginationInfo.setTotalRecordCount(totCnt);
			model.addAttribute("paginationInfo", paginationInfo);
		}

		return "egovframework/com/sym/ccm/zip/EgovCcmZipList";
	}

	/**
	 * 우편번호 수정화면
	 * 
	 * @param loginVO
	 * @param zip
	 * @param model
	 * @return "egovframework/com/sym/ccm/zip/EgovCcmZipModify"
	 * @throws Exception
	 */
	@PostMapping("/sym/ccm/zip/EgovCcmZipModifyView.do")
	@RequireAdmin
	public String updateZip(@ModelAttribute("loginVO") LoginVO loginVO, @ModelAttribute("zip") Zip zip, ZipVO searchVO,
			ModelMap model) throws Exception {
		model.addAttribute("searchList", searchVO.getSearchList());
		boolean isRoadAddr = "2".equals(searchVO.getSearchList());
		Zip vo = null;
		if (isRoadAddr) {
			vo = rdnmadZipService.selectZipDetail(zip);
		} else {
			vo = zipManageService.selectZipDetail(zip);
		}
		model.addAttribute("zip", vo);
		model.addAttribute("isRoadAddr", isRoadAddr);
		return "egovframework/com/sym/ccm/zip/EgovCcmZipModify";
	}

	/**
	 * 우편번호를 수정한다.
	 * 
	 * @param loginVO
	 * @param zip
	 * @param bindingResult
	 * @param searchVO
	 * @param model
	 * @return
	 * @throws Exception
	 */
	@PostMapping("/sym/ccm/zip/EgovCcmZipModify.do")
	@RequireAdmin
	public String updateZip(@ModelAttribute("loginVO") LoginVO loginVO, @ModelAttribute("zip") Zip zip,
			BindingResult bindingResult, ZipVO searchVO, ModelMap model, RedirectAttributes redirectAttributes)
			throws Exception {
		beanValidator.validate(zip, bindingResult);
		if (zip.getSn() == 0) {
			redirectAttributes.addAttribute("searchList", searchVO.getSearchList());
			return "redirect:/sym/ccm/zip/EgovCcmZipList.do";
		}
		boolean isRoadAddr = "2".equals(searchVO.getSearchList());
		if (!isRoadAddr && bindingResult.hasErrors()) {
			model.addAttribute("searchList", searchVO.getSearchList());
			return "egovframework/com/sym/ccm/zip/EgovCcmZipModify";
		}
		/*
		 * 2024-08-31 권태성 - 기존 코드에서 도로명주소 일 때 validate를 주석 처리해두어 주석을 유지함 else {
		 * beanValidator.validate(zip, bindingResult); if (bindingResult.hasErrors()){
		 * return "egovframework/com/sym/ccm/zip/EgovCcmZipModify"; } }
		 */

		zip.setLastUpdusrId(loginVO.getUniqId());
		if (isRoadAddr) {
			rdnmadZipService.updateZip(zip);
		} else {
			zipManageService.updateZip(zip);
		}
		// 2026.08.25 Spring 6 이관 조치 - 목록 분기값(searchList) 명시 전달
		redirectAttributes.addAttribute("searchList", searchVO.getSearchList());
		return "redirect:/sym/ccm/zip/EgovCcmZipList.do";
	}

	/**
	 * 주소정보연계 팝업을 위한 입력 페이지를 호출한다.
	 *
	 * @return
	 */
	@RequestMapping(value = "/sym/ccm/zip/EgovAdressPop.do")
	@RequireAdmin
	public String selectAddPop() {
		return "egovframework/com/sym/ccm/zip/EgovAdressPop";
	}
}