package egovframework.com.cop.sms.web;

import java.util.Map;

import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.egovframe.rte.ptl.mvc.tags.ui.pagination.PaginationInfo;
import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.support.SessionStatus;
import org.springframework.beans.factory.annotation.Autowired;
import org.springmodules.validation.commons.DefaultBeanValidator;

import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.util.EgovAuthorizationHelper;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.sms.service.EgovSmsInfoService;
import egovframework.com.cop.sms.service.Sms;
import egovframework.com.cop.sms.service.SmsVO;
import egovframework.com.utl.fcc.service.EgovStringUtil;
import javax.annotation.Resource;

/**
 * 문자메시지 서비스 컨트롤러 클래스
 * @author 공통컴포넌트개발팀 한성곤
 * @since 2009.06.18
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일      수정자           수정내용
 *  -------    --------    ---------------------------
 *   2009.06.18 한성곤          최초 생성
 *   2011.8.26	정진오			IncludedInfo annotation 추가
 *
 * </pre>
 */

@Controller
public class EgovSmsInfoController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

	@Resource(name = "EgovSmsInfoService")
	protected EgovSmsInfoService smsInfoService;

	@Resource(name = "propertiesService")
	protected EgovPropertyService propertyService;

	@Resource(name = "egovMessageSource")
	EgovMessageSource egovMessageSource;

	//private static final Logger LOGGER = LoggerFactory.getLogger(EgovSmsInfoController.class);

	/**
	 * 문자메시지 목록을 조회한다.
	 *
	 * @param smsVO
	 * @param model
	 * @return
	 */
	@IncludedInfo(name = "문자메시지", order = 310, gid = 40)
	@RequestMapping("/cop/sms/selectSmsList.do")
	public String selectSmsList(@ModelAttribute("searchVO") SmsVO smsVO, ModelMap model) {
		LoginVO user = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
   	 	// KISA 보안취약점 조치 (2018-12-10, 신용호)
        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

		smsVO.setUniqId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
		// 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639 유사) - 목록·건수도 상세와 같이 보낸 사람 본인 또는 관리자로 제한한다.
		smsVO.setAdminAt(EgovAuthorizationHelper.isAdmin() ? "Y" : "N");

		smsVO.setPageUnit(propertyService.getInt("pageUnit"));
		smsVO.setPageSize(propertyService.getInt("pageSize"));

		PaginationInfo paginationInfo = new PaginationInfo();

		paginationInfo.setCurrentPageNo(smsVO.getPageIndex());
		paginationInfo.setRecordCountPerPage(smsVO.getPageUnit());
		paginationInfo.setPageSize(smsVO.getPageSize());

		smsVO.setFirstIndex(paginationInfo.getFirstRecordIndex());
		smsVO.setLastIndex(paginationInfo.getLastRecordIndex());
		smsVO.setRecordCountPerPage(paginationInfo.getRecordCountPerPage());

		Map<String, Object> map = smsInfoService.selectSmsInfs(smsVO);
		int totCnt = Integer.parseInt((String) map.get("resultCnt"));

		paginationInfo.setTotalRecordCount(totCnt);

		model.addAttribute("resultList", map.get("resultList"));
		model.addAttribute("resultCnt", map.get("resultCnt"));
		model.addAttribute("paginationInfo", paginationInfo);

		return "egovframework/com/cop/sms/EgovSmsInfoList";
	}

	/**
	 * 문자메시지 전송(등록)을 위한 전송 페이지로 이동한다.
	 *
	 * @param smsVO
	 * @param model
	 * @return
	 */
	@PostMapping("/cop/sms/addSms.do")
	public String addSms(@ModelAttribute("searchVO") SmsVO smsVO, ModelMap model) {

		Sms sms = new Sms();

		model.addAttribute("sms", sms);

		return "egovframework/com/cop/sms/EgovSmsInfoRegist";
	}

	/**
	 * 문자메시지 전송을 요청한다.
	 *
	 * @param smsVO
	 * @param sms
	 * @param bindingResult
	 * @param status
	 * @param model
	 * @return
	 */
	@PostMapping("/cop/sms/insertSms.do")
	public String insertSms(@ModelAttribute("searchVO") SmsVO smsVO, @ModelAttribute("sms") Sms sms, BindingResult bindingResult, SessionStatus status, ModelMap model) {
		beanValidator.validate(sms, bindingResult);

		LoginVO user = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
		Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

		if (bindingResult.hasErrors()) {
			return "egovframework/com/cop/sms/EgovSmsInfoRegist";
		}

		// 수신 전화번호 검증: 최소 1개 이상 입력되어야 함
		boolean hasRecipient = false;
		String[] recptnTelno = sms.getRecptnTelno();
		if (recptnTelno != null) {
			for (String telno : recptnTelno) {
				if (telno != null && !telno.trim().isEmpty()) {
					hasRecipient = true;
					break;
				}
			}
		}

		if (!hasRecipient) {
			model.addAttribute("msg", "수신 전화번호를 최소 1개 이상 입력해 주세요.");
			return "egovframework/com/cop/sms/EgovSmsInfoRegist";
		}

		// 서버 점검 추가
		/*
		if (true) {
		    model.addAttribute("msg", "서버와의 연결이 정상적이지 않습니다.");
		    return "egovframework/com/cop/sms/EgovSmsInfoRegist";
		}
		*/

		if (isAuthenticated) {
			sms.setFrstRegisterId(user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));

			smsInfoService.insertSmsInf(sms);
		}

		return "forward:/cop/sms/selectSmsList.do";
	}

	/**
	 * 문자메시지에 대한 상세정보를 조회한다.
	 *
	 * @param smsVO
	 * @param model
	 * @return
	 */
	@PostMapping("/cop/sms/selectSms.do")
	public String selectSms(@ModelAttribute("searchVO") SmsVO smsVO, ModelMap model) {
		LoginVO user = (LoginVO) EgovUserDetailsHelper.getAuthenticatedUser();
   	 	// KISA 보안취약점 조치 (2018-12-10, 신용호)
        Boolean isAuthenticated = EgovUserDetailsHelper.isAuthenticated();

        if(!isAuthenticated) {
            return "redirect:/uat/uia/egovLoginUsr.do";
        }

		SmsVO vo = smsInfoService.selectSmsInf(smsVO);
		// 2026.11.25 KVE-2026-3296 조치 - 보낸 사람 본인 또는 관리자만 상세를 볼 수 있다
		EgovAuthorizationHelper.assertAdminOrOwner(vo == null ? null : vo.getFrstRegisterId());

		model.addAttribute("sessionUniqId", user == null ? "" : EgovStringUtil.isNullToString(user.getUniqId()));
		model.addAttribute("result", vo);

		return "egovframework/com/cop/sms/EgovSmsInfoDetail";
	}
}
