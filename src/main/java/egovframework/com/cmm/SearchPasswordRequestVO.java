package egovframework.com.cmm;


import lombok.Getter;
import lombok.Setter;

/**
 * @Class Name : SearchPasswordRequestVO.java
 * @Description : 비밀번호 찾기 요청 VO
 * @Modification Information
 *
 *<pre>
 * << 개정이력(Modification Information) >>
 *
 *   수정일              수정자          수정내용
 *   ----------  --------  ---------------------------
 *   2025.12.09            비밀번호 찾기 요청 VO 생성
 *   2026.05.27            Lombok @Getter/@Setter 적용
 *</pre>
 *
 *  @since 2025.12.09
 *  @version 1.0
 *  @see
 *
 */
@Getter
@Setter
public class SearchPasswordRequestVO extends BaseRequestVO{

	/**
	 *
	 */
	private static final long serialVersionUID = 1L;

	/** 아이디 */
	private String id;

	/** 이름 */
	private String name;

	/** 이메일주소 */
	private String email;

	/** 비밀번호 힌트 */
	private String passwordHint;

	/** 비밀번호 정답 */
	private String passwordCnsr;

}
