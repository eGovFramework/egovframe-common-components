package egovframework.com.cop.bbs.web;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Base64;

import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;

import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;

/**
 * 방명록 글의 비밀번호를 저장·비교한다.
 *
 * 저장 형식은 {pbkdf2}솔트$해시 이며 COMTNBBS.PASSWORD(200자)에 들어간다. 이 형식이 생기기 전에 저장된 값은 평문으로 보고 비교한다.
 */
final class EgovGuestPassword {

	private static final String PREFIX = "{pbkdf2}";
	private static final int ITERATIONS = 120000;
	private static final int SALT_BYTES = 16;
	private static final int HASH_BITS = 256;
	private static final SecureRandom RANDOM = new SecureRandom();

	private EgovGuestPassword() {
	}

	/** 저장할 값을 만든다. 비밀번호를 입력하지 않았으면 빈 값이다. */
	static String encode(String raw) {
		if (raw == null || raw.isEmpty()) {
			return "";
		}
		byte[] salt = new byte[SALT_BYTES];
		RANDOM.nextBytes(salt);
		return PREFIX + Base64.getEncoder().encodeToString(salt) + "$"
				+ Base64.getEncoder().encodeToString(hash(raw, salt));
	}

	/** 비밀번호 없이 쓴 글(Oracle 계열 DB 에서는 NULL)은 확인할 것이 없으므로 통과시킨다. 작성자 확인은 호출하는 쪽에서 한다. */
	static boolean matches(String raw, String stored) {
		if (stored == null || stored.isEmpty()) {
			return true;
		}
		if (raw == null || raw.isEmpty()) {
			return false;
		}
		int separator = stored.indexOf('$');
		if (!isEncoded(stored) || separator < 0) {
			return MessageDigest.isEqual(raw.getBytes(StandardCharsets.UTF_8), stored.getBytes(StandardCharsets.UTF_8));
		}
		byte[] salt = Base64.getDecoder().decode(stored.substring(PREFIX.length(), separator));
		return MessageDigest.isEqual(hash(raw, salt), Base64.getDecoder().decode(stored.substring(separator + 1)));
	}

	/** 방명록 화면에서 비밀번호를 넣어 쓴 글인지 확인한다. */
	static boolean isEncoded(String stored) {
		return stored != null && stored.startsWith(PREFIX);
	}

	private static byte[] hash(String raw, byte[] salt) {
		PBEKeySpec spec = new PBEKeySpec(raw.toCharArray(), salt, ITERATIONS, HASH_BITS);
		try {
			return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).getEncoded();
		} catch (GeneralSecurityException e) {
			throw new BaseRuntimeException(e);
		} finally {
			spec.clearPassword();
		}
	}
}
