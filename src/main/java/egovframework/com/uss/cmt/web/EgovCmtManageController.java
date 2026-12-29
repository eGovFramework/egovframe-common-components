package egovframework.com.uss.cmt.web;

import java.util.List;

import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.egovframe.rte.fdl.property.EgovPropertyService;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;

import egovframework.com.cmm.annotation.RequireAdmin;
import egovframework.com.cmm.EgovMessageSource;
import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.annotation.IncludedInfo;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uss.cmt.service.CmtDefaultVO;
import egovframework.com.uss.cmt.service.CmtManageVO;
import egovframework.com.uss.cmt.service.EgovCmtManageService;
import egovframework.com.utl.fcc.service.EgovDateUtil;
import javax.annotation.Resource;

/**
 * 업무사용자관련 요청을  비즈니스 클래스로 전달하고 처리된 결과를  해당
 * 웹 화면으로 전달하는  Controller를 정의한다
 * @author 표준프레임워크 개발팀
 * @since 2014.08.29
 * @version 1.0
 * @see
 *
 * <pre>
 * << 개정이력(Modification Information) >>
 *
 *  수정일          수정자       수정내용
 *  ----------    --------    ---------------------------
 *  2014.08.29     개발팀       최초 생성
 *  2019.01.10     이정은       출근 중복 확인, 퇴근 전 출근여부 확인 추가
 *
 * </pre>
 */
@Controller
public class EgovCmtManageController {

	/** cmtManageService */
    @Resource(name = "cmtManageService")
    private EgovCmtManageService cmtManageService;

    /** EgovPropertyService */
    @Resource(name = "propertiesService")
    protected EgovPropertyService propertiesService;

    /** egovCmtManageIdGnrService */
    @Resource(name = "egovCmtManageIdGnrService")
    private EgovIdGnrService idgenService;

    /** EgovMessageSource */
    @Resource(name = "egovMessageSource")
    EgovMessageSource egovMessageSource;

    /**
     * 출근 정보를 등록한다.
     * @param cmtManageVO 사용자등록정보
     * @param bindingResult 입력값검증용 bindingResult
     * @param model 화면모델
     * @return forward:/uss/cmt/EgovCmtMange.do
     * @throws Exception
     */
    @PostMapping("/uss/cmt/EgovCmtWrkStartInsert.do")
    @RequireAdmin
    public String insertWrkStartCmtInfo(@ModelAttribute("cmtManageVO") CmtManageVO cmtManageVO, BindingResult bindingResult, Model model) throws Exception {

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

        if (user != null && user.getUniqId() != null) {
            cmtManageVO.setEmplyrId(user.getUniqId());
        }
        if (user != null && user.getOrgnztId() != null) {
            cmtManageVO.setOrgnztId(user.getOrgnztId());
        }
        cmtManageVO.setWrktDt(EgovDateUtil.getToday());

        //출근 중복 확인
        String wrktmId = cmtManageService.selectWrktmId(cmtManageVO);
        if (wrktmId != null) {
            model.addAttribute("message", egovMessageSource.getMessage("ussCmt.cmtManageList.validate.wrkStartAlert")); //이미 출근 상태입니다.
            return "forward:/uss/cmt/EgovCmtManageList.do";
        } else {
            cmtManageService.insertWrkStartCmtInfo(cmtManageVO);
        }
        return "forward:/uss/cmt/EgovCmtManageList.do";
    }

    /**
     * 퇴근 정보를 등록한다.
     * @param cmtManageVO 사용자등록정보
     * @param bindingResult 입력값검증용 bindingResult
     * @param model 화면모델
     * @return forward:/uss/cmt/EgovCmtMange.do
     * @throws Exception
     */
    @PostMapping("/uss/cmt/EgovCmtWrkEndInsert.do")
    @RequireAdmin
    public String insertWrkEndCmtInfo(@ModelAttribute("cmtManageVO") CmtManageVO cmtManageVO, BindingResult bindingResult, Model model) throws Exception {

        LoginVO user = (LoginVO)EgovUserDetailsHelper.getAuthenticatedUser();

        if (user != null && user.getUniqId() != null) {
            cmtManageVO.setEmplyrId(user.getUniqId());
        }
        if (user != null && user.getOrgnztId() != null) {
            cmtManageVO.setOrgnztId(user.getOrgnztId());
        }
        cmtManageVO.setWrktDt(EgovDateUtil.getToday());

        // 출근여부 체크
        String wrktmId = cmtManageService.selectWrktmId(cmtManageVO);
        if (wrktmId != null) {
            cmtManageService.insertWrkEndCmtInfo(cmtManageVO);
            return "forward:/uss/cmt/EgovCmtManageList.do";
        }
        model.addAttribute("message",
                egovMessageSource.getMessage("ussCmt.cmtManageList.validate.wrkStartBeforeEndAlert"));// 먼저 출근등록을 해주세요.
        return "forward:/uss/cmt/EgovCmtManageList.do";

    }

    /**
     * 출퇴근목록을 조회한다. (paging)
     * @param userSearchVO 검색조건정보
     * @param model 화면모델
     * @return cmm/uss/umt/EgovCmtManageList
     * @throws Exception
     */
    @IncludedInfo(name = "출퇴근관리", order = 950, gid = 50)
    // KISA 보안취약점 조치(KVE-2026-3620 유사) - 같은 컨트롤러의 다른 기능과 같이 관리자 전용
    @RequireAdmin
    @RequestMapping(value = "/uss/cmt/EgovCmtManageList.do")
    public String selectUserCmtList(@ModelAttribute("cmtSearchVO") CmtDefaultVO cmtSearchVO, ModelMap model) throws Exception {

        List<CmtManageVO> resultList = cmtManageService.selectCmtInfoList(cmtSearchVO);
        model.addAttribute("resultList", resultList);

        return "egovframework/com/uss/cmt/EgovCmtManageList";
    }

}
