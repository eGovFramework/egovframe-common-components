package egovframework.com.uat.uia.service.impl;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Proxy;
import java.util.HashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.test.util.ReflectionTestUtils;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cop.ems.service.EgovSndngMailRegistService;
import egovframework.com.cop.ems.service.SndngMailVO;
import egovframework.com.utl.sim.service.EgovFileScrty;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) 회귀 테스트 - 임시 비밀번호 만료와 변경.
 *
 * <ul>
 * <li>비밀번호 찾기는 임시 비밀번호 발급 내역(암호문, 만료 시각)을 남긴다.</li>
 * <li>유효 시간이 지난 임시 비밀번호로는 로그인할 수 없다.</li>
 * <li>임시 비밀번호를 쓰는 동안에는 "사용 중"으로 판정되고, 비밀번호를 바꾸면 풀린다.</li>
 * </ul>
 */
class EgovLoginServiceImplTmprPasswordTest {

	private static final String ID = "victim01";
	private static final String USER_SE = "GNR";
	private static final Pattern TEMP_PASSWORD = Pattern.compile("임시 비밀번호는 ([a-z0-9]{8}) 입니다");
	private static final long MINUTE = 60000L;

	/** 회원 테이블의 비밀번호(암호문) */
	private String memberPassword;
	/** 임시 비밀번호 발급 내역 */
	private Map<String, Object> issued;
	private String mailBody;
	private long now;
	private EgovLoginServiceImpl service;

	@BeforeEach
	void setUp() throws Exception {
		memberPassword = EgovFileScrty.encryptPassword("oldPassword1!", ID);
		issued = null;
		now = 1800000000000L;

		LoginDAO dao = new LoginDAO() {
			@Override
			public LoginVO searchPassword(LoginVO vo) {
				LoginVO found = new LoginVO();
				found.setPassword(memberPassword);
				return found;
			}

			@Override
			public LoginVO actionLogin(LoginVO vo) {
				if (!ID.equals(vo.getId()) || !USER_SE.equals(vo.getUserSe()) || !memberPassword.equals(vo.getPassword())) {
					return null;
				}
				LoginVO found = new LoginVO();
				found.setId(ID);
				found.setUserSe(USER_SE);
				found.setPassword(memberPassword);
				return found;
			}

			@Override
			public void updatePassword(LoginVO vo) {
				memberPassword = vo.getPassword();
			}

			@Override
			public Map<?, ?> selectTmprPassword(Map<?, ?> map) {
				return ID.equals(map.get("id")) && USER_SE.equals(map.get("userSe")) ? issued : null;
			}

			@Override
			public void insertTmprPassword(Map<?, ?> map) {
				issued = new HashMap<>();
				for (Map.Entry<?, ?> entry : map.entrySet()) {
					issued.put(String.valueOf(entry.getKey()), entry.getValue());
				}
			}

			@Override
			public void deleteTmprPassword(Map<?, ?> map) {
				issued = null;
			}
		};
		EgovSndngMailRegistService mail = (EgovSndngMailRegistService) Proxy.newProxyInstance(
				EgovSndngMailRegistService.class.getClassLoader(),
				new Class<?>[] { EgovSndngMailRegistService.class }, (proxy, method, args) -> {
					mailBody = ((SndngMailVO) args[0]).getEmailCn();
					return true;
				});
		service = new EgovLoginServiceImpl() {
			@Override
			long currentTimeMillis() {
				return now;
			}

			@Override
			int tmprPasswordExpireMin() {
				return 30;
			}
		};
		ReflectionTestUtils.setField(service, "loginDAO", dao);
		ReflectionTestUtils.setField(service, "sndngMailRegistService", mail);
	}

	private LoginVO user() {
		LoginVO vo = new LoginVO();
		vo.setId(ID);
		vo.setUserSe(USER_SE);
		vo.setEmail("victim@example.com");
		return vo;
	}

	private LoginVO login(String password) throws Exception {
		LoginVO vo = user();
		vo.setPassword(password);
		return service.actionLogin(vo);
	}

	private boolean loggedIn(LoginVO result) {
		return result != null && ID.equals(result.getId());
	}

	/** 비밀번호 찾기를 실행하고 메일로 나간 임시 비밀번호를 돌려준다. */
	private String issueTmprPassword() throws Exception {
		assertTrue(service.searchPassword(user()));
		Matcher matcher = TEMP_PASSWORD.matcher(mailBody);
		assertTrue(matcher.find());
		return matcher.group(1);
	}

	@Test
	void searchPasswordRecordsIssuedPasswordWithExpiry() throws Exception {
		String tmprPassword = issueTmprPassword();

		assertEquals(EgovFileScrty.encryptPassword(tmprPassword, ID), issued.get("password"), "발급 내역에는 암호문만 남긴다.");
		assertEquals(memberPassword, issued.get("password"));
		assertEquals(14, String.valueOf(issued.get("expirePnttm")).length());
		assertTrue(String.valueOf(issued.get("expirePnttm")).compareTo(String.valueOf(issued.get("issuPnttm"))) > 0);
		assertTrue(mailBody.contains("30분"), "메일에 유효 시간을 알린다.");
	}

	@Test
	void tmprPasswordLogsInOnlyUntilItExpires() throws Exception {
		String tmprPassword = issueTmprPassword();

		now += 29 * MINUTE;
		assertTrue(loggedIn(login(tmprPassword)), "유효 시간 안에는 로그인된다.");

		now += 2 * MINUTE;
		assertFalse(loggedIn(login(tmprPassword)), "유효 시간이 지난 임시 비밀번호로는 로그인할 수 없다.");
		assertFalse(loggedIn(login("wrongPassword1!")));
	}

	@Test
	void ordinaryPasswordIsNotAffected() throws Exception {
		assertTrue(loggedIn(login("oldPassword1!")), "임시 비밀번호를 발급받지 않은 계정은 종전대로 로그인된다.");
		assertFalse(service.isTemporaryPasswordInUse(user()));
	}

	@Test
	void tmprPasswordIsInUseUntilChanged() throws Exception {
		String tmprPassword = issueTmprPassword();
		assertTrue(service.isTemporaryPasswordInUse(user()));

		assertEquals("fail.user.passwordUpdate1", service.changeTemporaryPassword(user(), "notTheTmpr1", "NewPassword1!"));
		assertEquals("fail.user.tmprPasswordSame", service.changeTemporaryPassword(user(), tmprPassword, tmprPassword));
		assertTrue(service.isTemporaryPasswordInUse(user()), "실패한 변경으로는 풀리지 않는다.");

		assertNull(service.changeTemporaryPassword(user(), tmprPassword, "NewPassword1!"));
		assertFalse(service.isTemporaryPasswordInUse(user()));
		assertNull(issued, "변경하면 발급 내역을 지운다.");
		assertTrue(loggedIn(login("NewPassword1!")));
		assertFalse(loggedIn(login(tmprPassword)));
	}

	@Test
	void changingPasswordElsewhereAlsoEndsTmprState() throws Exception {
		issueTmprPassword();
		// 다른 화면(회원 비밀번호 변경 등)이 회원 테이블의 비밀번호만 바꾼 경우
		memberPassword = EgovFileScrty.encryptPassword("ChangedElsewhere1!", ID);

		assertFalse(service.isTemporaryPasswordInUse(user()), "지금 비밀번호가 발급한 임시 비밀번호가 아니면 사용 중이 아니다.");
		assertNull(issued, "남은 발급 내역은 지운다.");

		now += 24 * 60 * MINUTE;
		assertTrue(loggedIn(login("ChangedElsewhere1!")), "바꾼 비밀번호는 만료 대상이 아니다.");
	}

	@Test
	void expiredTmprPasswordCanStillBeChangedBySessionAlreadyLoggedIn() throws Exception {
		String tmprPassword = issueTmprPassword();
		now += 31 * MINUTE;

		assertTrue(service.isTemporaryPasswordInUse(user()), "만료돼도 바꾸기 전까지는 변경 강제 대상이다.");
		assertNull(service.changeTemporaryPassword(user(), tmprPassword, "NewPassword1!"));
		assertTrue(loggedIn(login("NewPassword1!")));
	}

	@Test
	void reissueReplacesPreviousRecord() throws Exception {
		String first = issueTmprPassword();
		now += 10 * MINUTE;
		String second = issueTmprPassword();

		assertEquals(EgovFileScrty.encryptPassword(second, ID), issued.get("password"));
		now += 25 * MINUTE; // 첫 발급 기준으로는 35분, 재발급 기준으로는 25분
		assertTrue(loggedIn(login(second)), "유효 시간은 재발급 시각부터 센다.");
		if (!first.equals(second)) {
			assertFalse(loggedIn(login(first)));
		}
	}
}
