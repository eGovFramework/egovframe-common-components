package egovframework.com.sec.ram.web;

import org.egovframe.rte.fdl.access.bean.AuthorityResourceMetadata;
import org.egovframe.rte.fdl.security.bean.EgovReloadableFilterInvocationSecurityMetadataSource;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Component;

import egovframework.com.cmm.service.EgovProperties;

/**
 * 관리 화면에서 바꾼 권한과 롤을 인증 방식(Globals.Auth)에 맞춰 다시 읽는다.
 *
 * <p>세션 인증은 사용자별 권한과 URL 롤을, Spring Security 인증은 URL 롤을 메모리에 두고 판정한다.
 * 저장이 커밋된 뒤(서비스 메서드가 끝난 뒤) 호출해야 한다.</p>
 */
@Component
public class EgovAuthorityReloader {

	private static final Logger LOGGER = LoggerFactory.getLogger(EgovAuthorityReloader.class);

	/** Security Role Reload */
	@Autowired(required = false)
	private EgovReloadableFilterInvocationSecurityMetadataSource egovReloadableFilterInvocationSecurityMetadataSource;

	/** Access(Session) Role Reload */
	@Autowired(required = false)
	private AuthorityResourceMetadata authorityResourceMetadata;

	/**
	 * 현재 인증 방식의 권한 정보를 데이터베이스에서 다시 읽는다.
	 * @exception Exception
	 */
	public void reload() throws Exception {
		String authType = EgovProperties.getProperty("Globals.Auth").trim();
		if ("security".equals(authType)) {
			if (egovReloadableFilterInvocationSecurityMetadataSource != null) {
				egovReloadableFilterInvocationSecurityMetadataSource.reload();
				LOGGER.info("### Security - Role Mappings reloaded.");
			} else {
				LOGGER.debug("### Security - EgovReloadableFilterInvocationSecurityMetadataSource bean not available.");
			}
		} else if ("session".equals(authType)) {
			if (authorityResourceMetadata != null) {
				authorityResourceMetadata.reload();
				LOGGER.info("### Access(Session) - Authorities and Role Mappings reloaded.");
			} else {
				LOGGER.debug("### Access(Session) - AuthorityResourceMetadata bean not available.");
			}
		}
	}

}
