package egovframework.com.ssi.syi.ims.web;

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
import egovframework.com.ssi.syi.ims.service.CntcMessage;
import egovframework.com.ssi.syi.ims.service.CntcMessageItem;
import egovframework.com.ssi.syi.ims.service.CntcMessageItemVO;
import egovframework.com.ssi.syi.ims.service.CntcMessageVO;
import egovframework.com.ssi.syi.ims.service.EgovCntcMessageService;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import javax.annotation.Resource;

/**
 *

 * @version 1.0
 * @see
 *
 *      <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------

 *
 * Copyright (C) 2009 by MOPAS  All rights reserved.
 *      </pre>
 */
/**
 * 연계메시지 관리에 관한 요청을 받아 서비스 클래스로 요청을 전달하고 서비스클래스에서 처리한 결과를 웹 화면으로 전달을 위한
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
 *   20110.8.26  정진오          IncludedInfo annotation 추가
 *   2025.06.27  이백행          컨트리뷰션 PMD로 소프트웨어 보안약점 진단하고 제거하기-LocalVariableNamingConventions(지역 변수 명명 규칙)
 *
 *      </pre>
 */
@Controller
public class EgovCntcMessageController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

	@Resource(name = "CntcMessageService")
	private EgovCntcMessageService cntcMessageService;

	/** EgovIdGnrService */
	@Resource(name = "egovCntcMessageIdGnrService")
	private EgovIdGnrService idgenService;

	/** EgovIdGnrService */
	@Resource(name = "egovCntcMessageItemIdGnrService")
	private EgovIdGnrService idgenServiceItem;

	/** EgovPropertyService */
	@Resource(name = "propertiesService")
	protected EgovPropertyService propertiesService;

	/**
	 * 연계메시지를 삭제한다.
	 * 
	 * @param loginVO
	 * @param cntcMessage
	 * @param model
	 * @return "forward:/ssi/syi/ims/EgovCcmAdministCodeList.do"
	 * @throws Exception
	 */
	@PostMapping("/ssi/syi/ims/removeCntcMessage.do")
	@RequireAdmin
	public String deleteCntcMessage(CntcMessage cntcMessage, ModelMap model) throws Exception {

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		cntcMessage.setLastUpdusrId(uniqId);


		cntcMessageService.deleteCntcMessage(cntcMessage);
		return "forward:/ssi/syi/ims/getCntcMessageList.do";
	}

	/**
	 * 연계메시지항목을 삭제한다.
	 * 
	 * @param loginVO
	 * @param cntcMessageItem
	 * @param model
	 * @return "forward:/ssi/syi/ims/EgovCcmAdministCodeList.do"
	 * @throws Exception
	 */
	@PostMapping("/ssi/syi/ims/removeCntcMessageItem.do")
	@RequireAdmin
	public String deleteCntcMessageItem(CntcMessageItem cntcMessageItem, ModelMap model) throws Exception {

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		cntcMessageItem.setLastUpdusrId(uniqId);


		cntcMessageService.deleteCntcMessageItem(cntcMessageItem);
		return "forward:/ssi/syi/ims/getCntcMessageList.do";
	}

	/**
	 * 연계메시지 등록 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessage
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/addCntcMessage.do", params = "!cmd")
	@RequireAdmin
	public String insertCntcMessageView(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessage") CntcMessage cntcMessage,
			ModelMap model) throws Exception {
		// 연계메시지 리스트박스 데이터
		CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
		searchCntcMessageVO.setRecordCountPerPage(999999);
		searchCntcMessageVO.setFirstIndex(0);
		searchCntcMessageVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
		model.addAttribute("cntcMessageList", cntcMessageList);

		return "egovframework/com/ssi/syi/ims/EgovCntcMessageRegist";
	}

	/**
	 * 연계메시지를 등록한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessage
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/addCntcMessage.do", params = "cmd=Regist")
	@RequireAdmin
	public String insertCntcMessage(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessage") CntcMessage cntcMessage,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcMessage, bindingResult);

		if (bindingResult.hasErrors()) {
			// 연계메시지 리스트박스 데이터
			CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
			searchCntcMessageVO.setRecordCountPerPage(999999);
			searchCntcMessageVO.setFirstIndex(0);
			searchCntcMessageVO.setSearchCondition("CodeList");
			List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
			model.addAttribute("cntcMessageList", cntcMessageList);

			return "egovframework/com/ssi/syi/ims/EgovCntcMessageRegist";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		cntcMessage.setFrstRegisterId(uniqId);

		// ID Generation
		String sCntcMessageId = idgenService.getNextStringId();
		cntcMessage.setCntcMessageId(sCntcMessageId);

		cntcMessageService.insertCntcMessage(cntcMessage);
		return "forward:/ssi/syi/ims/getCntcMessageList.do";
	}

	/**
	 * 연계메시지 항목 등록 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessageItem
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/addCntcMessageItem.do", params = "!cmd")
	@RequireAdmin
	public String insertCntcMessageItemView(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessageItem") CntcMessageItem cntcMessageItem,
			ModelMap model) throws Exception {
		// 연계메시지 리스트박스 데이터
		CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
		searchCntcMessageVO.setRecordCountPerPage(999999);
		searchCntcMessageVO.setFirstIndex(0);
		searchCntcMessageVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
		model.addAttribute("cntcMessageList", cntcMessageList);

		return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemRegist";
	}

	/**
	 * 연계메시지 항목을 등록한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessageItem
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemRegist"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/addCntcMessageItem.do", params = "cmd=Regist")
	@RequireAdmin
	public String insertCntcMessageItem(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessageItem") CntcMessageItem cntcMessageItem,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcMessageItem, bindingResult);

		if (bindingResult.hasErrors()) {
			// 연계메시지 리스트박스 데이터
			CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
			searchCntcMessageVO.setRecordCountPerPage(999999);
			searchCntcMessageVO.setFirstIndex(0);
			searchCntcMessageVO.setSearchCondition("CodeList");
			List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
			model.addAttribute("cntcMessageList", cntcMessageList);

			return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemRegist";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());
		cntcMessageItem.setFrstRegisterId(uniqId);

		// ID Generation
		String sItemId = idgenServiceItem.getNextStringId();
		cntcMessageItem.setItemId(sItemId);

		cntcMessageService.insertCntcMessageItem(cntcMessageItem);
		return "forward:/ssi/syi/ims/getCntcMessageDetail.do";
	}

	/**
	 * 연계메시지 상세내역을 조회한다.
	 * 
	 * @param searchVO 검색조건
	 * @param cntcMessage
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCcmCntcMessageDetail"
	 * @throws Exception
	 */
	@PostMapping("/ssi/syi/ims/getCntcMessageDetail.do")
	@RequireAdmin
	public String selectCntcMessageDetail(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessage") CntcMessage cntcMessage,
			@ModelAttribute("cntcMessageItemVO") CntcMessageItemVO cntcMessageItemVO, ModelMap model) throws Exception {
		/* 연계메시지 상세 */
		CntcMessage vo = cntcMessageService.selectCntcMessageDetail(cntcMessage);
		model.addAttribute("result", vo);

		/* 연계메시지항목 리스트 */
		cntcMessageItemVO.setRecordCountPerPage(9999999);
		cntcMessageItemVO.setFirstIndex(0);

		cntcMessageItemVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageItemList = cntcMessageService.selectCntcMessageItemList(cntcMessageItemVO);
		model.addAttribute("cntcMessageItemList", cntcMessageItemList);

		return "egovframework/com/ssi/syi/ims/EgovCntcMessageDetail";
	}

	/**
	 * 연계메시지 목록을 조회한다.
	 * 
	 * @param loginVO
	 * @param searchVO
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCcmCntcMessageList"
	 * @throws Exception
	 */
	@IncludedInfo(name = "연계메시지관리", listUrl = "/ssi/syi/ims/getCntcMessageList.do", order = 1230, gid = 70)
	// KISA 보안취약점 조치(KVE-2026-3620 유사) - 같은 컨트롤러의 다른 기능과 같이 관리자 전용
	@RequireAdmin
	@RequestMapping(value = "/ssi/syi/ims/getCntcMessageList.do")
	public String selectCntcMessageList(@ModelAttribute("searchVO") CntcMessageVO searchVO, ModelMap model)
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

		List<EgovMap> resultList = cntcMessageService.selectCntcMessageList(searchVO);
		model.addAttribute("resultList", resultList);

		int totCnt = cntcMessageService.selectCntcMessageListTotCnt(searchVO);
		paginationInfo.setTotalRecordCount(totCnt);
		model.addAttribute("paginationInfo", paginationInfo);

		return "egovframework/com/ssi/syi/ims/EgovCntcMessageList";
	}

	/**
	 * 연계메시지 수정 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessage
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/updateCntcMessage.do", params = "!cmd")
	@RequireAdmin
	public String updateCntcMessageView(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessage") CntcMessage cntcMessage,
			ModelMap model) throws Exception {
		// 연계메시지 리스트박스 데이터
		CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
		searchCntcMessageVO.setRecordCountPerPage(999999);
		searchCntcMessageVO.setFirstIndex(0);
		searchCntcMessageVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
		model.addAttribute("cntcMessageList", cntcMessageList);

		CntcMessage vo = cntcMessageService.selectCntcMessageDetail(cntcMessage);
		model.addAttribute("cntcMessage", vo);

		return "egovframework/com/ssi/syi/ims/EgovCntcMessageUpdt";
	}

	/**
	 * 연계메시지를 수정한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessage
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/updateCntcMessage.do", params = "cmd=Modify")
	@RequireAdmin
	public String updateCntcMessage(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessage") CntcMessage cntcMessage,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcMessage, bindingResult);


		if (bindingResult.hasErrors()) {
			// 연계메시지 리스트박스 데이터
			CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
			searchCntcMessageVO.setRecordCountPerPage(999999);
			searchCntcMessageVO.setFirstIndex(0);
			searchCntcMessageVO.setSearchCondition("CodeList");
			List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
			model.addAttribute("cntcMessageList", cntcMessageList);

			return "egovframework/com/ssi/syi/ims/EgovCntcMessageUpdt";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cntcMessage.setLastUpdusrId(uniqId);
		cntcMessageService.updateCntcMessage(cntcMessage);
		return "forward:/ssi/syi/ims/getCntcMessageList.do";
	}

	/**
	 * 연계메시지항목 수정 화면으로 이동한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessageItem
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/updateCntcMessageItem.do", params = "!cmd")
	@RequireAdmin
	public String updateCntcMessageItemView(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessageItem") CntcMessageItem cntcMessageItem,
			ModelMap model) throws Exception {
		// 연계메시지 리스트박스 데이터
		CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
		searchCntcMessageVO.setRecordCountPerPage(999999);
		searchCntcMessageVO.setFirstIndex(0);
		searchCntcMessageVO.setSearchCondition("CodeList");
		List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
		model.addAttribute("cntcMessageList", cntcMessageList);

		CntcMessageItem vo = cntcMessageService.selectCntcMessageItemDetail(cntcMessageItem);
		model.addAttribute("cntcMessageItem", vo);

		return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemUpdt";
	}

	/**
	 * 연계메시지항목을 수정한다.
	 *
	 * @param searchVO 검색조건
	 * @param cntcMessageItem
	 * @param bindingResult
	 * @param model
	 * @return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemUpdt"
	 * @throws Exception
	 */
	@PostMapping(value = "/ssi/syi/ims/updateCntcMessageItem.do", params = "cmd=Modify")
	@RequireAdmin
	public String updateCntcMessageItem(@ModelAttribute("searchVO") CntcMessageVO searchVO,
			@ModelAttribute("cntcMessageItem") CntcMessageItem cntcMessageItem,
			BindingResult bindingResult, ModelMap model) throws Exception {
		beanValidator.validate(cntcMessageItem, bindingResult);


		if (bindingResult.hasErrors()) {
			// 연계메시지 리스트박스 데이터
			CntcMessageVO searchCntcMessageVO = new CntcMessageVO();
			searchCntcMessageVO.setRecordCountPerPage(999999);
			searchCntcMessageVO.setFirstIndex(0);
			searchCntcMessageVO.setSearchCondition("CodeList");
			List<EgovMap> cntcMessageList = cntcMessageService.selectCntcMessageList(searchCntcMessageVO);
			model.addAttribute("cntcMessageList", cntcMessageList);

			return "egovframework/com/ssi/syi/ims/EgovCntcMessageItemUpdt";
		}

		// 로그인VO에서 사용자 정보 가져오기
		LoginVO loginVO = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		String uniqId = loginVO == null ? "" : EgovStringUtil.isNullToString(loginVO.getUniqId());

		cntcMessageItem.setLastUpdusrId(uniqId);
		cntcMessageService.updateCntcMessageItem(cntcMessageItem);
		return "forward:/ssi/syi/ims/getCntcMessageList.do";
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