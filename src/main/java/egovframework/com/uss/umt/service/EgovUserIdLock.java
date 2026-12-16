package egovframework.com.uss.umt.service;

import java.util.Locale;
import java.util.concurrent.locks.Lock;
import java.util.concurrent.locks.ReentrantLock;

/**
 * 사용자 등록의 아이디 중복 확인과 등록을 아이디별로 한 번에 하나씩만 실행하게 하는 잠금.
 *
 * <p>KISA 보안취약점 조치(유사 기능 추가 조치) - 일반회원·기업회원·업무사용자는 테이블이 따로라 세 유형에 걸친 유일 제약이 없다.
 * 등록 서비스가 중복을 확인한 뒤 등록하는데, 같은 아이디의 요청 둘이 동시에 들어오면 둘 다 확인을 통과할 수 있다.
 * 컨트롤러가 등록 서비스 호출(트랜잭션 커밋까지)을 이 잠금으로 감싸 그 틈을 없앤다.</p>
 *
 * <p>잠금은 한 WAS 프로세스 안에서만 유효하다. 여러 대로 운영하면 DB 에서 세 유형에 걸친 유일성을 따로 보장해야 한다.</p>
 */
public final class EgovUserIdLock {

	private static final Lock[] LOCKS = new Lock[64];

	static {
		for (int i = 0; i < LOCKS.length; i++) {
			LOCKS[i] = new ReentrantLock();
		}
	}

	private EgovUserIdLock() {
	}

	/**
	 * 아이디에 해당하는 잠금을 잡아 돌려준다. 호출한 쪽이 finally 에서 unlock() 한다.
	 * 대소문자·앞뒤 공백만 다른 아이디는 같은 잠금을 쓴다.
	 */
	public static Lock acquire(String userId) {
		String key = userId == null ? "" : userId.trim().toLowerCase(Locale.ROOT);
		Lock lock = LOCKS[(key.hashCode() & 0x7fffffff) % LOCKS.length];
		lock.lock();
		return lock;
	}
}
