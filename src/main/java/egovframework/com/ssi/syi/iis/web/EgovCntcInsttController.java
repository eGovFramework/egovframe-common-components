package egovframework.com.ssi.syi.iis.web;

import egovframework.com.cmm.annotation.RequireAdmin;

import java.util.List;
import java.util.Map;

import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.psl.dataaccess.util.EgovMap;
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
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.ssi.syi.iis.service.CntcInstt;
import egovframework.com.ssi.syi.iis.service.CntcInsttVO;
import egovframework.com.ssi.syi.iis.service.CntcService;
import egovframework.com.ssi.syi.iis.service.CntcServiceVO;
import egovframework.com.ssi.syi.iis.service.CntcSystem;
import egovframework.com.ssi.syi.iis.service.CntcSystemVO;
import egovframework.com.ssi.syi.iis.service.EgovCntcInsttService;
import egovframework.com.ssi.syi.ims.service.CntcMessageVO;
import egovframework.com.ssi.syi.ims.service.EgovCntcMessageService;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import javax.annotation.Resource;

/**
 *

 * 
 * @version 1.0
 * @see
 *
 *      <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------

 * Copyright (C) 2009 by MOPAS  All rights reserved.
 *      </pre>
 */
/**
 * 연계기관 관리에 관한 요청을 받아 서비스 클래스로 요청을 전달하고 서비스클래스에서 처리한 결과를 웹 화면으로 전달을 위한
 * Controller를 정의한다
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
 *   2009.04.01  이중호          최초 생성
 *   2011.08.26  정진오          IncludedInfo annotation 추가
 *   2011.09.14  서준식          연계시스템 수정시 입력 데이터 표신 안되는 문제 수정
 *   2025.06.27  이백행          컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-LocalVariableNamingConventions(지역 변수 명명 규칙)
 *   2026.07.09  EricSeokgon      PMD UseCollectionIsEmpty: size() > 0 대신 !isEmpty() 사용
 *
 *      </pre>
 */
@Controller
public class EgovCntcInsttController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

	@Resource(name = "CntcInsttService")
	private EgovCntcInsttService cntcInsttService;

	@Resource(name = "CntcMessageService")
	private EgovCntcMessageService cntcMessageService;

	/** EgovIdGnrService */
	@Resource(name = "egovCntcInsttIdGnrService")
	private EgovIdGnrService idgenService;

	/** EgovIdGnrService */
	@Resource(name = "egovCntcSystemIdGnrService")
	private EgovIdGnrService idgenServiceSys;

	/** EgovIdGnrService */
	@Resource(name = "egovCntcServiceIdGnrService")
	private EgovIdGnrService idgenServiceSvc;

	/** EgovPropertyService */
	@Resource(name = "propertiesService")
	protected EgovPropertyService propertiesService;

	/**
	 * 연계기관을 삭제한다.
	 * 
	 * @param loginVO
	 * @param cntcInstt
	 * @param model
	 * @return "forward:/ssi/syi/iis/EgovCcmAdministCodeList.do"
	 * @throws Exception
	 */
	@PostMapping("/ssi/syi/iis/removeCntcInstt.do")
	@RequireAdmin
	public String deleteCntcInstt(CntcInstt cntcInstt, ModelMap model) throws Exception {

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());


		cntcInstt.setLastUpdusrId(uniqId);
		cntcInsttService.deleteCntcInstt(cntcInstt);
		return "forward:/ssi/syi/iis/getCntcInsttList.do";
	}

	/**
	 * 연계시스템을 삭제한다.
	 * 
	 * @param loginVO
	 * @param cntcSystem
	 * @param model
	 * @return "forward:/ssi/syi/iis/EgovCcmAdministCodeList.do"
	 * @throws Exception
	 */
	@PostMapping("/ssi/syi/iis/removeCntcSystem.do")
	@RequireAdmin
	public String deleteCntcSystem(CntcSystem cntcSystem, ModelMap model) throws Exception {

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());


		cntcSystem.setLastUpdusrId(uniqId);
		cntcInsttService.deleteCntcSystem(cntcSystem);
		return "forward:/ssi/syi/iis/getCntcInsttList.do";
	}

	/**
	 * 연계서비스를 삭제한다.
	 * 
	 * @param loginVO
	 * @param cntcSystem
	 * @param model
	 * @return "forward:/ssi/syi/iis/EgovCcmAdministCodeList.do"
	 * @throws Exception
	 */
	@PostMapping("/ssi/syi/iis/removeCntcService.do")
	@RequireAdmin
	public String deleteCntcService(CntcService cntcService, ModelMap model) throws Exception {

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());


		cntcService.setLastUpdusrId(uniqId);
		cntcInsttService.deleteCntcService(cntcService);
		return "forward:/ssi/syi/iis/getCntcInsttList.do";
	}

	/**
	 * 연계기관 등록 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcInstt
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcInsttRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/addCntcInstt.do", params = "!cmd")
	@RequireAdmin
	public String insertCntcInsttView(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcInstt") CntcInstt cntcInstt,
			ModelMap model) throws Exception {
		return "egovframework/com/ssi/syi/iis/EgovCntcInsttRegist";
	}

	/**
	 * 연계기관을 등록한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcInstt
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcInsttRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/addCntcInstt.do", params = "cmd=Regist")
	@RequireAdmin
	public String insertCntcInstt(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcInstt") CntcInstt cntcInstt,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcInstt, bindingResult);

		if (bindingResult.hasErrors()) {
			return "egovframework/com/ssi/syi/iis/EgovCntcInsttRegist";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		cntcInstt.setFrstRegisterId(uniqId);

		// ID Generation
		String sInsttId = idgenService.getNextStringId();
		cntcInstt.setInsttId(sInsttId);

		cntcInsttService.insertCntcInstt(cntcInstt);

		return "forward:/ssi/syi/iis/getCntcInsttList.do";
	}

	/**
	 * 연계시스템 등록 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcSystem
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcSystemRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/addCntcSystem.do", params = "!cmd")
	@RequireAdmin
	public String insertCntcSystemView(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcSystem") CntcSystem cntcSystem,
			ModelMap model) throws Exception {
		// 연계기관 리스트박스 데이터
		CntcInsttVO searchCntcInsttVO;
		searchCntcInsttVO = new CntcInsttVO();
		searchCntcInsttVO.setRecordCountPerPage(999999);
		searchCntcInsttVO.setFirstIndex(0);
		searchCntcInsttVO.setSearchCondition("CodeList");
		List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
		model.addAttribute("cntcInsttList", cntcInsttList);

		return "egovframework/com/ssi/syi/iis/EgovCntcSystemRegist";
	}

	/**
	 * 연계시스템을 등록한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcSystem
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcSystemRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/addCntcSystem.do", params = "cmd=Regist")
	@RequireAdmin
	public String insertCntcSystem(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcSystem") CntcSystem cntcSystem,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcSystem, bindingResult);

		if (bindingResult.hasErrors()) {
			// 연계기관 리스트박스 데이터
			CntcInsttVO searchCntcInsttVO;
			searchCntcInsttVO = new CntcInsttVO();
			searchCntcInsttVO.setRecordCountPerPage(999999);
			searchCntcInsttVO.setFirstIndex(0);
			searchCntcInsttVO.setSearchCondition("CodeList");
			List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
			model.addAttribute("cntcInsttList", cntcInsttList);

			return "egovframework/com/ssi/syi/iis/EgovCntcSystemRegist";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		cntcSystem.setFrstRegisterId(uniqId);

		// ID Generation
		String sSysId = idgenServiceSys.getNextStringId();
		cntcSystem.setSysId(sSysId);

		cntcInsttService.insertCntcSystem(cntcSystem);
		return "forward:/ssi/syi/iis/getCntcInsttDetail.do";
	}

	/**
	 * 연계서비스 등록 화면으로 이동한다.
	 *
	 * @param cntcService
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcServiceRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/addCntcService.do", params = "!cmd")
	@RequireAdmin
	public String insertCntcServiceView(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcService") CntcService cntcService,
			ModelMap model) throws Exception {
		
		// 연계기관 리스트박스 데이터
		CntcInsttVO searchCntcInsttVO;
		searchCntcInsttVO = new CntcInsttVO();
		searchCntcInsttVO.setRecordCountPerPage(999999);
		searchCntcInsttVO.setFirstIndex(0);
		searchCntcInsttVO.setSearchCondition("CodeList");
		List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
		model.addAttribute("cntcInsttList", cntcInsttList);

		// 연계시스템 리스트박스 데이터
		CntcSystemVO searchCntcSystemVO;
		searchCntcSystemVO = new CntcSystemVO();
		searchCntcSystemVO.setRecordCountPerPage(999999);
		searchCntcSystemVO.setFirstIndex(0);
		searchCntcSystemVO.setSearchCondition("CodeList");
		if ("".equals(cntcService.getInsttId())) {
			if (!cntcInsttList.isEmpty()) {
				EgovMap emp = cntcInsttList.get(0);
				cntcService.setInsttId(emp.get("insttId").toString());
			}
		}
		searchCntcSystemVO.setInsttId(cntcService.getInsttId());
		List<EgovMap> cntcSystemList = cntcInsttService.selectCntcSystemList(searchCntcSystemVO);
		model.addAttribute("cntcSystemList", cntcSystemList);

		// 연계메시지 리스트박스 데이터
		CntcMessageVO searchCntcMessageVO;
		searchCntcMessageVO = new CntcMessageVO();
		searchCntcMessageVO.setRecordCountPerPage(999999);
		searchCntcMessageVO.setFirstIndex(0);
		searchCntcMessageVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
		model.addAttribute("cntcMessageList", cntcMessageList);

		return "egovframework/com/ssi/syi/iis/EgovCntcServiceRegist";
	}

	/**
	 * 연계서비스를 등록한다.
	 *
	 * @param cntcService
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcServiceRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/addCntcService.do", params = "cmd=Regist")
	@RequireAdmin
	public String insertCntcService(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcService") CntcService cntcService,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcService, bindingResult);

		if (bindingResult.hasErrors()) {
			// 연계기관 리스트박스 데이터
			CntcInsttVO searchCntcInsttVO;
			searchCntcInsttVO = new CntcInsttVO();
			searchCntcInsttVO.setRecordCountPerPage(999999);
			searchCntcInsttVO.setFirstIndex(0);
			searchCntcInsttVO.setSearchCondition("CodeList");
			List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
			model.addAttribute("cntcInsttList", cntcInsttList);

			// 연계시스템 리스트박스 데이터
			CntcSystemVO searchCntcSystemVO;
			searchCntcSystemVO = new CntcSystemVO();
			searchCntcSystemVO.setRecordCountPerPage(999999);
			searchCntcSystemVO.setFirstIndex(0);
			searchCntcSystemVO.setSearchCondition("CodeList");
			if ("".equals(cntcService.getInsttId())) {
				if (!cntcInsttList.isEmpty()) {
					EgovMap emp = cntcInsttList.get(0);
					cntcService.setInsttId(emp.get("insttId").toString());
				}
			}
			searchCntcSystemVO.setInsttId(cntcService.getInsttId());
			List<EgovMap> cntcSystemList = cntcInsttService.selectCntcSystemList(searchCntcSystemVO);
			model.addAttribute("cntcSystemList", cntcSystemList);

			// 연계메시지 리스트박스 데이터
			CntcMessageVO searchCntcMessageVO;
			searchCntcMessageVO = new CntcMessageVO();
			searchCntcMessageVO.setRecordCountPerPage(999999);
			searchCntcMessageVO.setFirstIndex(0);
			searchCntcMessageVO.setSearchCondition("CodeList");
			List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
			model.addAttribute("cntcMessageList", cntcMessageList);

			return "egovframework/com/ssi/syi/iis/EgovCntcServiceRegist";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		cntcService.setFrstRegisterId(uniqId);

		// ID Generation
		String sSvcId = idgenServiceSvc.getNextStringId();
		cntcService.setSvcId(sSvcId);

		cntcInsttService.insertCntcService(cntcService);
		return "forward:/ssi/syi/iis/getCntcInsttDetail.do";
	}

	/**
	 * 연계기관 상세내역을 조회한다.
	 * 
	 * @param loginVO
	 * @param cntcInstt
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCcmCntcInsttDetail"
	 * @throws Exception
	 */
	@PostMapping("/ssi/syi/iis/getCntcInsttDetail.do")
	@RequireAdmin
	public String selectCntcInsttDetail(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcInstt") CntcInstt cntcInstt,
			@ModelAttribute("cntcSystemVO") CntcSystemVO cntcSystemVO,
			@ModelAttribute("cntcServiceVO") CntcServiceVO cntcServiceVO, ModelMap model) throws Exception {
		// 연계메시지 리스트박스 데이터
		CntcMessageVO searchCntcMessageVO;
		searchCntcMessageVO = new CntcMessageVO();
		searchCntcMessageVO.setRecordCountPerPage(999999);
		searchCntcMessageVO.setFirstIndex(0);
		searchCntcMessageVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
		model.addAttribute("cntcMessageList", cntcMessageList);

		/* 연계기관 상세 */
		CntcInstt vo = cntcInsttService.selectCntcInsttDetail(cntcInstt);
		model.addAttribute("result", vo);

		/* 연계시스템 리스트 */
		cntcSystemVO.setRecordCountPerPage(999999);
		cntcSystemVO.setFirstIndex(0);
		cntcSystemVO.setSearchCondition("CodeList");
		List<EgovMap> cntcSystemList = cntcInsttService.selectCntcSystemList(cntcSystemVO);
		model.addAttribute("cntcSystemList", cntcSystemList);

		/* 연계서비스 리스트 */
		cntcServiceVO.setRecordCountPerPage(999999);
		cntcServiceVO.setFirstIndex(0);
		cntcServiceVO.setSearchCondition("CodeList_InsttId");
		List<EgovMap> cntcServiceList = cntcInsttService.selectCntcServiceList(cntcServiceVO);
		model.addAttribute("cntcServiceList", cntcServiceList);

		return "egovframework/com/ssi/syi/iis/EgovCntcInsttDetail";
	}

	/**
	 * 연계기관 목록을 조회한다.
	 * 
	 * @param loginVO
	 * @param searchVO
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcInsttList"
	 * @throws Exception
	 */
	@IncludedInfo(name = "연계기관관리", listUrl = "/ssi/syi/iis/getCntcInsttList.do", order = 1240, gid = 70)
	// KISA 보안취약점 조치(KVE-2026-3620 유사) - 같은 컨트롤러의 다른 기능과 같이 관리자 전용
	@RequireAdmin
	@RequestMapping(value = "/ssi/syi/iis/getCntcInsttList.do")
	public String selectCntcInsttList(@ModelAttribute("searchVO") CntcInsttVO searchVO, ModelMap model)
			throws Exception {
		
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

		List<EgovMap> resultList = cntcInsttService.selectCntcInsttList(searchVO);
		model.addAttribute("resultList", resultList);

		int totCnt = cntcInsttService.selectCntcInsttListTotCnt(searchVO);
		paginationInfo.setTotalRecordCount(totCnt);
		model.addAttribute("paginationInfo", paginationInfo);

		return "egovframework/com/ssi/syi/iis/EgovCntcInsttList";
	}

	/**
	 * 연계기관 수정 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcInstt
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcInsttUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/updateCntcInstt.do", params = "!cmd")
	@RequireAdmin
	public String updateCntcInsttView(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcInstt") CntcInstt cntcInstt,
			ModelMap model) throws Exception {
		// 2026.07.13 KISA 보안취약점 조치
		LoginVO _loginVO = EgovAuthorizationHelper.assertLoginUser();

		CntcInstt vo = cntcInsttService.selectCntcInsttDetail(cntcInstt);
		model.addAttribute("cntcInstt", vo);

		return "egovframework/com/ssi/syi/iis/EgovCntcInsttUpdt";
	}

	/**
	 * 연계기관을 수정한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcInstt
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcInsttUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/updateCntcInstt.do", params = "cmd=Modify")
	@RequireAdmin
	public String updateCntcInstt(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcInstt") CntcInstt cntcInstt,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcInstt, bindingResult);


		if (bindingResult.hasErrors()) {
			return "egovframework/com/ssi/syi/iis/EgovCntcInsttUpdt";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cntcInstt.setLastUpdusrId(uniqId);
		cntcInsttService.updateCntcInstt(cntcInstt);
		return "forward:/ssi/syi/iis/getCntcInsttList.do";
	}

	/**
	 * 연계시스템 수정 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcSystem
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcSystemUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/updateCntcSystem.do", params = "!cmd")
	@RequireAdmin
	public String updateCntcSystemView(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcSystem") CntcSystem cntcSystem,
			ModelMap model) throws Exception {

		// 연계기관 리스트박스 데이터
		CntcInsttVO searchCntcInsttVO;
		searchCntcInsttVO = new CntcInsttVO();
		searchCntcInsttVO.setRecordCountPerPage(999999);
		searchCntcInsttVO.setFirstIndex(0);
		searchCntcInsttVO.setSearchCondition("CodeList");
		List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
		model.addAttribute("cntcInsttList", cntcInsttList);

		CntcSystem vo = cntcInsttService.selectCntcSystemDetail(cntcSystem);
		model.addAttribute("cntcSystem", vo);

		return "egovframework/com/ssi/syi/iis/EgovCntcSystemUpdt";
	}

	/**
	 * 연계시스템을 수정한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcSystem
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcSystemUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/updateCntcSystem.do", params = "cmd=Modify")
	@RequireAdmin
	public String updateCntcSystem(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcSystem") CntcSystem cntcSystem,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcSystem, bindingResult);


		if (bindingResult.hasErrors()) {
			// 연계기관 리스트박스 데이터
			CntcInsttVO searchCntcInsttVO;
			searchCntcInsttVO = new CntcInsttVO();
			searchCntcInsttVO.setRecordCountPerPage(999999);
			searchCntcInsttVO.setFirstIndex(0);
			searchCntcInsttVO.setSearchCondition("CodeList");
			List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
			model.addAttribute("cntcInsttList", cntcInsttList);

			return "egovframework/com/ssi/syi/iis/EgovCntcSystemUpdt";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cntcSystem.setLastUpdusrId(uniqId);
		cntcInsttService.updateCntcSystem(cntcSystem);
		return "forward:/ssi/syi/iis/getCntcInsttList.do";
	}

	/**
	 * 연계서비스 수정 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcService
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcServiceUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/updateCntcService.do", params = "!cmd")
	@RequireAdmin
	public String updateCntcServiceView(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcService") CntcService cntcService,
			ModelMap model) throws Exception {
		// 연계기관 리스트박스 데이터
		CntcInsttVO searchCntcInsttVO;
		searchCntcInsttVO = new CntcInsttVO();
		searchCntcInsttVO.setRecordCountPerPage(999999);
		searchCntcInsttVO.setFirstIndex(0);
		searchCntcInsttVO.setSearchCondition("CodeList");
		List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
		model.addAttribute("cntcInsttList", cntcInsttList);

		// 연계시스템 리스트박스 데이터
		CntcSystemVO searchCntcSystemVO;
		searchCntcSystemVO = new CntcSystemVO();
		searchCntcSystemVO.setRecordCountPerPage(999999);
		searchCntcSystemVO.setFirstIndex(0);
		searchCntcSystemVO.setSearchCondition("CodeList");
		if ("".equals(cntcService.getInsttId())) {
			if (!cntcInsttList.isEmpty()) {
				EgovMap emp = cntcInsttList.get(0);
				cntcService.setInsttId(emp.get("insttId").toString());
			}
		}
		searchCntcSystemVO.setInsttId(cntcService.getInsttId());
		List<EgovMap> cntcSystemList = cntcInsttService.selectCntcSystemList(searchCntcSystemVO);
		model.addAttribute("cntcSystemList", cntcSystemList);

		// 연계메시지 리스트박스 데이터
		CntcMessageVO searchCntcMessageVO;
		searchCntcMessageVO = new CntcMessageVO();
		searchCntcMessageVO.setRecordCountPerPage(999999);
		searchCntcMessageVO.setFirstIndex(0);
		searchCntcMessageVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
		model.addAttribute("cntcMessageList", cntcMessageList);

		CntcService vo = cntcInsttService.selectCntcServiceDetail(cntcService);
		model.addAttribute("cntcService", vo);

		return "egovframework/com/ssi/syi/iis/EgovCntcServiceUpdt";
	}

	/**
	 * 연계서비스를 수정한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcService
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/iis/EgovCntcServiceUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/iis/updateCntcService.do", params = "cmd=Modify")
	@RequireAdmin
	public String updateCntcService(@ModelAttribute("searchVO") CntcInsttVO searchVO,
			@ModelAttribute("cntcService") CntcService cntcService,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcService, bindingResult);


		if (bindingResult.hasErrors()) {
			// 연계기관 리스트박스 데이터
			CntcInsttVO searchCntcInsttVO;
			searchCntcInsttVO = new CntcInsttVO();
			searchCntcInsttVO.setRecordCountPerPage(999999);
			searchCntcInsttVO.setFirstIndex(0);
			searchCntcInsttVO.setSearchCondition("CodeList");
			List<EgovMap> cntcInsttList = cntcInsttService.selectCntcInsttList(searchCntcInsttVO);
			model.addAttribute("cntcInsttList", cntcInsttList);

			// 연계시스템 리스트박스 데이터
			CntcSystemVO searchCntcSystemVO;
			searchCntcSystemVO = new CntcSystemVO();
			searchCntcSystemVO.setRecordCountPerPage(999999);
			searchCntcSystemVO.setFirstIndex(0);
			searchCntcSystemVO.setSearchCondition("CodeList");
			if ("".equals(cntcService.getInsttId())) {
				if (!cntcInsttList.isEmpty()) {
					EgovMap emp = cntcInsttList.get(0);
					cntcService.setInsttId(emp.get("insttId").toString());
				}
			}
			searchCntcSystemVO.setInsttId(cntcService.getInsttId());
			List<EgovMap> cntcSystemList = cntcInsttService.selectCntcSystemList(searchCntcSystemVO);
			model.addAttribute("cntcSystemList", cntcSystemList);

			// 연계메시지 리스트박스 데이터
			CntcMessageVO searchCntcMessageVO;
			searchCntcMessageVO = new CntcMessageVO();
			searchCntcMessageVO.setRecordCountPerPage(999999);
			searchCntcMessageVO.setFirstIndex(0);
			searchCntcMessageVO.setSearchCondition("CodeList");
			List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
			model.addAttribute("cntcMessageList", cntcMessageList);

			return "egovframework/com/ssi/syi/iis/EgovCntcServiceUpdt";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cntcService.setLastUpdusrId(uniqId);
		cntcInsttService.updateCntcService(cntcService);
		return "forward:/ssi/syi/iis/getCntcInsttList.do";
	}

	/**
	 * Map 내용을 확인한다.
	 * 
	 * @param commandMap
	 * @return
	 */
	public String printParameterMap(@RequestParam Map<?, ?> commandMap) {
		StringBuilder ret = new StringBuilder();
		for (Map.Entry<?, ?> entry : commandMap.entrySet()) {
			ret.append("key:").append(entry.getKey()).append(" value:").append(entry.getValue());
		}
		return ret.toString();
	}


}