package egovframework.com.uat.uia.web;

import org.springframework.stereotype.Controller;
import org.springframework.ui.ModelMap;
import org.springframework.validation.BindingResult;
import org.springframework.web.bind.annotation.ModelAttribute;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.beans.factory.annotation.Autowired;
import org.springmodules.validation.commons.DefaultBeanValidator;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.uat.uia.service.EgovLoginService;
import egovframework.com.uat.uia.service.TmprPasswordChangeVO;
import javax.annotation.Resource;
import javax.servlet.http.HttpServletRequest;
import javax.servlet.http.HttpSession;

/**
 * 임시 비밀번호 변경
 *
 * <p>2026.12.10 KISA 보안취약점 조치(KVE-2026-3639). 비밀번호 찾기로 받은 임시 비밀번호로 로그인한 사용자가
 * 새 비밀번호를 정하는 화면이다. 변경 대상은 항상 로그인 사용자 본인이다.</p>
 *
 * @since 2026.12.10
 */
@Controller
public class EgovTmprPasswordController {

	/** Validation 관련 */
	@Autowired
	private DefaultBeanValidator beanValidator;

	private static final String VIEW = "egovframework/com/uat/uia/EgovTmprPasswordChange";
	private static final String LOGIN = "redirect:/uat/uia/egovLoginUsr.do";
	private static final String MAIN = "redirect:/uat/uia/actionMain.do";

	@Resource(name = "loginService")
	private EgovLoginService loginService;

	/**
	 * 임시 비밀번호 변경 화면
	 */
	@RequestMapping(EgovTmprPasswordChangeInterceptor.CHANGE_VIEW_PATH)
	public String changeView(ModelMap model) throws Exception {
		LoginVO user = loginUser();
		if (user == null) {
			return LOGIN;
		}
		if (!loginService.isTemporaryPasswordInUse(user)) {
			return MAIN;
		}
		model.addAttribute("tmprPasswordChangeVO", new TmprPasswordChangeVO());
		model.addAttribute("loginId", user.getId());
		return VIEW;
	}

	/**
	 * 임시 비밀번호를 새 비밀번호로 바꾼다.
	 */
	@PostMapping(EgovTmprPasswordChangeInterceptor.CHANGE_PATH)
	public String change(@ModelAttribute("tmprPasswordChangeVO") TmprPasswordChangeVO tmprPasswordChangeVO,
			BindingResult bindingResult, HttpServletRequest request, ModelMap model) throws Exception {
		beanValidator.validate(tmprPasswordChangeVO, bindingResult);
		LoginVO user = loginUser();
		if (user == null) {
			return LOGIN;
		}
		model.addAttribute("loginId", user.getId());

		String resultMsg = null;
		if (!bindingResult.hasErrors()) {
			if (!tmprPasswordChangeVO.getPassword().equals(tmprPasswordChangeVO.getPassword2())) {
				resultMsg = "fail.user.passwordUpdate2";
			} else {
				resultMsg = loginService.changeTemporaryPassword(user, tmprPasswordChangeVO.getOldPassword(),
						tmprPasswordChangeVO.getPassword());
				if (resultMsg == null) {
					HttpSession session = request.getSession(false);
					if (session != null) {
						session.removeAttribute(EgovTmprPasswordChangeInterceptor.CHECKED_USER_ATTRIBUTE);
					}
					return MAIN;
				}
			}
		}

		// 입력한 비밀번호는 화면으로 되돌려 보내지 않는다
		tmprPasswordChangeVO.setOldPassword("");
		tmprPasswordChangeVO.setPassword("");
		tmprPasswordChangeVO.setPassword2("");
		model.addAttribute("resultMsg", resultMsg);
		return VIEW;
	}

	private static LoginVO loginUser() {
		if (!Boolean.TRUE.equals(EgovUserDetailsHelper.isAuthenticated())) {
			return null;
		}
		Object principal = EgovUserDetailsHelper.getAuthenticatedUser();
		return principal instanceof LoginVO ? (LoginVO) principal : null;
	}
}
