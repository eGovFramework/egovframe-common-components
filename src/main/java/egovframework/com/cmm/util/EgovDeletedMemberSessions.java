package egovframework.com.cmm.util;

import java.util.HashSet;
import java.util.Set;

import org.egovframe.rte.fdl.security.userdetails.EgovUserDetails;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.security.core.session.SessionInformation;
import org.springframework.security.core.session.SessionRegistry;
import org.springframework.stereotype.Component;

import egovframework.com.cmm.LoginVO;

/**
 * 삭제한 회원이 로그인해 둔 세션을 만료시킨다.
 *
 * <p>Spring Security 인증은 로그인할 때 읽은 권한을 세션에 두므로 회원을 삭제해도 세션이 끝날 때까지 계속 쓸 수 있다.
 * 만료시킨 세션은 다음 요청에서 로그아웃된다. 세션 인증(Globals.Auth=session)에는 세션 목록이 없어 아무것도 하지 않는다.</p>
 */
@Component
public class EgovDeletedMemberSessions {

	/** Spring Security 인증일 때만 등록되는 로그인 세션 목록 */
	@Autowired(required = false)
	private SessionRegistry sessionRegistry;

	/**
	 * 삭제한 회원의 세션을 모두 만료시킨다. 삭제가 커밋된 뒤 호출한다.
	 * @param checkedIdForDel 회원 관리 화면의 삭제 대상(예: {@code USR01:고유ID,USR03:고유ID})
	 */
	public void expire(String checkedIdForDel) {
		if (sessionRegistry == null || checkedIdForDel == null) {
			return;
		}

		Set<String> uniqIds = new HashSet<>();
		for (String member : checkedIdForDel.split(",")) {
			String[] id = member.split(":");
			if (id.length > 1) {
				uniqIds.add(id[1]);
			}
		}

		for (Object principal : sessionRegistry.getAllPrincipals()) {
			for (SessionInformation session : sessionRegistry.getAllSessions(principal, false)) {
				// 목록은 로그인 ID 로 묶이므로, 같은 ID 를 다시 쓴 회원과 구분하려면 세션마다 고유ID 를 확인해야 한다.
				if (session.getPrincipal() instanceof EgovUserDetails user && user.getEgovUserVO() instanceof LoginVO login
						&& uniqIds.contains(login.getUniqId())) {
					session.expireNow();
				}
			}
		}
	}

}
