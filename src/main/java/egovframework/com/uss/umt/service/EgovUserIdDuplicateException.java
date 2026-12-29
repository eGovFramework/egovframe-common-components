package egovframework.com.uss.umt.service;

/**
 * 이미 쓰이는 아이디로 사용자를 등록하려 할 때 던진다.
 *
 * <p>KISA 보안취약점 조치(KVE-2026-3649) - 일반회원·기업회원·업무사용자는 테이블이 따로라 DB 제약으로는
 * 아이디가 겹치는 것을 막지 못한다. 등록 서비스가 세 유형 전체에서 중복을 확인하고, 겹치면 이 예외로 등록을 거부한다.</p>
 */
public class EgovUserIdDuplicateException extends RuntimeException {

	private static final long serialVersionUID = 1L;

	public EgovUserIdDuplicateException(String message) {
		super(message);
	}
}
