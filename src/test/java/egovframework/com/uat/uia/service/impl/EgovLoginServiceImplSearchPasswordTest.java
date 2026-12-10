package egovframework.com.uat.uia.service.impl;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import org.junit.jupiter.api.Test;
import org.springframework.test.util.ReflectionTestUtils;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cop.ems.service.EgovSndngMailRegistService;
import egovframework.com.cop.ems.service.SndngMailVO;
import egovframework.com.utl.sim.service.EgovFileScrty;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) 회귀 테스트 - 비밀번호 찾기.
 *
 * <ul>
 * <li>발송 기록용 본문에는 임시 비밀번호가 없다.</li>
 * <li>메일 발송에 실패하면 비밀번호를 바꾸지 않는다.</li>
 * <li>발송에 성공하면 메일로 보낸 임시 비밀번호로 바꾼다.</li>
 * </ul>
 */
class EgovLoginServiceImplSearchPasswordTest {

	private static final Pattern TEMP_PASSWORD = Pattern.compile("임시 비밀번호는 ([a-z0-9]{8}) 입니다");

	private final List<String> events = new ArrayList<>();
	private SndngMailVO sentMail;
	private String recordedBody;
	private LoginVO updatedPassword;

	private EgovLoginServiceImpl service(boolean mailResult) {
		LoginDAO dao = new LoginDAO() {
			@Override
			public LoginVO searchPassword(LoginVO vo) {
				LoginVO found = new LoginVO();
				found.setPassword("stored-hash");
				return found;
			}

			@Override
			public void updatePassword(LoginVO vo) {
				events.add("updatePassword");
				updatedPassword = vo;
			}

			@Override
			public void deleteTmprPassword(java.util.Map<?, ?> map) {
				// 임시 비밀번호 발급 내역은 EgovLoginServiceImplTmprPasswordTest 에서 확인한다
			}

			@Override
			public void insertTmprPassword(java.util.Map<?, ?> map) {
				// 위와 같음
			}
		};
		EgovSndngMailRegistService mail = (EgovSndngMailRegistService) Proxy.newProxyInstance(
				EgovSndngMailRegistService.class.getClassLoader(),
				new Class<?>[] { EgovSndngMailRegistService.class }, (proxy, method, args) -> {
					if ("insertSndngMail".equals(method.getName())) {
						events.add("insertSndngMail");
						sentMail = (SndngMailVO) args[0];
						recordedBody = args.length > 1 ? (String) args[1] : sentMail.getEmailCn();
						return mailResult;
					}
					return false;
				});
		EgovLoginServiceImpl service = new EgovLoginServiceImpl();
		ReflectionTestUtils.setField(service, "loginDAO", dao);
		ReflectionTestUtils.setField(service, "sndngMailRegistService", mail);
		return service;
	}

	private LoginVO request() {
		LoginVO vo = new LoginVO();
		vo.setId("victim01");
		vo.setName("피해자");
		vo.setEmail("victim@example.com");
		vo.setUserSe("GNR");
		return vo;
	}

	private String tempPasswordOf(SndngMailVO mail) {
		Matcher matcher = TEMP_PASSWORD.matcher(mail.getEmailCn());
		assertTrue(matcher.find(), "보내는 본문에는 임시 비밀번호가 있어야 한다.");
		return matcher.group(1);
	}

	@Test
	void recordBodyDoesNotContainTempPassword() throws Exception {
		assertTrue(service(true).searchPassword(request()));

		String tempPassword = tempPasswordOf(sentMail);
		assertNotEquals(sentMail.getEmailCn(), recordedBody, "기록용 본문은 보내는 본문과 달라야 한다.");
		assertFalse(recordedBody.contains(tempPassword), "발송 기록에 임시 비밀번호가 남으면 안 된다.");
	}

	@Test
	void passwordIsNotChangedWhenMailFails() throws Exception {
		assertFalse(service(false).searchPassword(request()));

		assertEquals(Arrays.asList("insertSndngMail"), events, "발송에 실패하면 비밀번호를 바꾸지 않아야 한다.");
	}

	@Test
	void passwordIsChangedToMailedOneAfterMailSucceeds() throws Exception {
		assertTrue(service(true).searchPassword(request()));

		assertEquals(Arrays.asList("insertSndngMail", "updatePassword"), events, "발송에 성공한 뒤에 비밀번호를 바꿔야 한다.");
		assertEquals("victim01", updatedPassword.getId());
		assertEquals("GNR", updatedPassword.getUserSe());
		assertEquals(EgovFileScrty.encryptPassword(tempPasswordOf(sentMail), "victim01"), updatedPassword.getPassword());
	}
}
