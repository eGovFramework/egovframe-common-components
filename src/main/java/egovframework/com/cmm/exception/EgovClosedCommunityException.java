package egovframework.com.cmm.exception;

/**
 * 사용이 중지된 커뮤니티의 게시판·글에 접근할 때 발생하는 예외.
 *
 * <p>EgovAccessDeniedException 과 같이 접근거부 화면(403)으로 처리하되, 화면에는 사용중지 안내를 보여 준다.</p>
 */
public class EgovClosedCommunityException extends EgovAccessDeniedException {

	private static final long serialVersionUID = 1L;

	public EgovClosedCommunityException(String message) {
		super(message);
	}

}
