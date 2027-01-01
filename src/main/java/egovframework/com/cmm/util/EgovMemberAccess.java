package egovframework.com.cmm.util;

import java.util.HashSet;
import java.util.Objects;
import java.util.Set;

import org.egovframe.rte.fdl.security.userdetails.EgovUserDetails;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.security.core.session.SessionInformation;
import org.springframework.security.core.session.SessionRegistry;
import org.springframework.stereotype.Component;

import egovframework.com.cmm.LoginVO;
import jakarta.annotation.Resource;

/**
 * 회원을 삭제하거나 승인을 취소하면 이미 로그인한 세션에서도 권한을 쓸 수 없게 한다.
 *
 * <p>Spring Security 인증은 로그인할 때 읽은 권한을 세션에 두므로 그 회원의 세션을 만료시킨다(다음 요청에서 로그아웃).
 * 세션 인증은 메모리에 둔 권한으로 판정하므로 권한을 다시 읽는다. 모두 변경이 커밋된 뒤 호출해야 한다.</p>
 */
@Component
public class EgovMemberAccess {

	/** 로그인할 수 있는 회원 상태(COM013 회원 가입 승인 상태) */
	private static final String APPROVED = "P";

	/** Spring Security 인증일 때만 등록되는 로그인 세션 목록 */
	@Autowired(required = false)
	private SessionRegistry sessionRegistry;

	@Resource(name = "egovAuthorityReloader")
	private EgovAuthorityReloader egovAuthorityReloader;

	/**
	 * 회원을 삭제한 뒤 호출한다.
	 * @param checkedIdForDel 회원 관리 화면의 삭제 대상(예: {@code USR01:고유ID,USR03:고유ID})
	 * @exception Exception
	 */
	public void deleted(String checkedIdForDel) throws Exception {
		Set<String> uniqIds = new HashSet<>();
		for (String member : checkedIdForDel.split(",")) {
			String[] id = member.split(":");
			if (id.length > 1) {
				uniqIds.add(id[1]);
			}
		}
		revoke(uniqIds);
	}

	/**
	 * 회원정보를 수정한 뒤 호출한다. 상태가 그대로면 아무것도 하지 않는다.
	 * @param uniqId 회원 고유ID
	 * @param before 수정하기 전 회원 상태
	 * @param after 수정한 회원 상태
	 * @exception Exception
	 */
	public void statusChanged(String uniqId, String before, String after) throws Exception {
		if (!Objects.equals(before, after)) {
			revoke(APPROVED.equals(after) ? Set.of() : Set.of(uniqId));
		}
	}

	private void revoke(Set<String> uniqIds) throws Exception {
		// 권한을 다시 읽다가 실패해도 세션은 막히도록 먼저 만료시킨다.
		if (sessionRegistry != null && !uniqIds.isEmpty()) {
			expireSessions(uniqIds);
		}
		egovAuthorityReloader.reload();
	}

	private void expireSessions(Set<String> uniqIds) {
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
