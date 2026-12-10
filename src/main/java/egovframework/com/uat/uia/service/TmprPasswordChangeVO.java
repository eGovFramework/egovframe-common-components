package egovframework.com.uat.uia.service;

import java.io.Serializable;

import org.egovframe.rte.ptl.reactive.validation.EgovNullCheck;
import org.egovframe.rte.ptl.reactive.validation.EgovPwdCheck;

import lombok.Getter;
import lombok.Setter;

/**
 * 임시 비밀번호 변경 요청 값
 *
 * <p>비밀번호 찾기로 받은 임시 비밀번호로 로그인한 사용자가 새 비밀번호를 정할 때 쓴다.
 * 대상 사용자는 요청 값이 아니라 로그인 정보로 정하므로 ID 필드를 두지 않는다.</p>
 *
 * @since 2026.12.10
 */
@Getter
@Setter
public class TmprPasswordChangeVO implements Serializable {

	private static final long serialVersionUID = 1L;

	/** 메일로 받은 임시 비밀번호 */
	@EgovNullCheck
	private String oldPassword = "";

	/** 새 비밀번호 */
	@EgovNullCheck
	@EgovPwdCheck
	private String password = "";

	/** 새 비밀번호 확인 */
	@EgovNullCheck
	private String password2 = "";
}
