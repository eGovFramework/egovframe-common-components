package egovframework.com.cop.ems.service.impl;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

import org.egovframe.rte.fdl.idgnr.EgovIdGnrService;
import org.junit.jupiter.api.Test;
import org.springframework.test.util.ReflectionTestUtils;

import egovframework.com.cop.ems.service.EgovSndngMailService;
import egovframework.com.cop.ems.service.SndngMailVO;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) 회귀 테스트 - 발송 본문과 기록용 본문 분리.
 *
 * <p>수신자에게는 실제 본문을 보내고, 발송 기록(DB 행, 요청 XML)에는 기록용 본문만 남긴다.</p>
 */
class EgovSndngMailRegistServiceImplRecordBodyTest {

	private static final String REAL_BODY = "고객님의 임시 비밀번호는 ab1cd2ef 입니다.";
	private static final String RECORD_BODY = "기록용 본문";

	private final List<String> insertedBodies = new ArrayList<>();
	private final List<String> sentBodies = new ArrayList<>();
	private final List<String> xmlBodies = new ArrayList<>();
	private final List<String> updatedCodes = new ArrayList<>();

	private EgovSndngMailRegistServiceImpl service(boolean sendResult) {
		SndngMailRegistDAO dao = new SndngMailRegistDAO() {
			@Override
			public SndngMailVO insertSndngMail(SndngMailVO vo) {
				insertedBodies.add(vo.getEmailCn());
				return vo;
			}

			@Override
			public SndngMailVO updateSndngMail(SndngMailVO vo) {
				updatedCodes.add(vo.getSndngResultCode());
				return vo;
			}
		};
		EgovIdGnrService idGnr = (EgovIdGnrService) Proxy.newProxyInstance(EgovIdGnrService.class.getClassLoader(),
				new Class<?>[] { EgovIdGnrService.class },
				(proxy, method, args) -> "getNextStringId".equals(method.getName()) ? "MAILMSG_000000000001" : null);
		EgovSndngMailService sender = (EgovSndngMailService) Proxy.newProxyInstance(
				EgovSndngMailService.class.getClassLoader(), new Class<?>[] { EgovSndngMailService.class },
				(proxy, method, args) -> {
					sentBodies.add(((SndngMailVO) args[0]).getEmailCn());
					return sendResult;
				});
		EgovSndngMailRegistServiceImpl service = new EgovSndngMailRegistServiceImpl() {
			@Override
			public boolean trnsmitXmlData(SndngMailVO vo) {
				xmlBodies.add(vo.getEmailCn());
				return true;
			}
		};
		ReflectionTestUtils.setField(service, "sndngMailRegistDAO", dao);
		ReflectionTestUtils.setField(service, "egovMailMsgIdGnrService", idGnr);
		ReflectionTestUtils.setField(service, "egovSndngMailService", sender);
		return service;
	}

	private SndngMailVO mail() {
		SndngMailVO vo = new SndngMailVO();
		vo.setDsptchPerson("webmaster");
		vo.setRecptnPerson("victim@example.com");
		vo.setSj("제목");
		vo.setEmailCn(REAL_BODY);
		vo.setAtchFileId("");
		return vo;
	}

	@Test
	void recordGetsRecordBodyAndRecipientGetsRealBody() {
		assertTrue(service(true).insertSndngMail(mail(), RECORD_BODY));

		assertEquals(Arrays.asList(RECORD_BODY), insertedBodies, "DB 에는 기록용 본문만 저장해야 한다.");
		assertEquals(Arrays.asList(REAL_BODY), sentBodies, "수신자에게는 실제 본문을 보내야 한다.");
		assertEquals(Arrays.asList(RECORD_BODY), xmlBodies, "요청 XML 에도 기록용 본문만 남겨야 한다.");
	}

	@Test
	void recordBodyIsKeptWhenSendFails() {
		assertFalse(service(false).insertSndngMail(mail(), RECORD_BODY));

		assertEquals(Arrays.asList(RECORD_BODY), insertedBodies);
		assertEquals(Arrays.asList("F"), updatedCodes, "발송 실패가 기록돼야 한다.");
		assertTrue(xmlBodies.isEmpty());
	}

	@Test
	void sentMailIsNotReportedAsFailedWhenRequestXmlCannotBeSaved() {
		EgovSndngMailRegistServiceImpl service = service(true);
		EgovSndngMailRegistServiceImpl failing = new EgovSndngMailRegistServiceImpl() {
			@Override
			public boolean trnsmitXmlData(SndngMailVO vo) {
				throw new IllegalStateException("cannot write request xml");
			}
		};
		for (String field : new String[] { "sndngMailRegistDAO", "egovMailMsgIdGnrService", "egovSndngMailService" }) {
			ReflectionTestUtils.setField(failing, field, ReflectionTestUtils.getField(service, field));
		}

		assertTrue(failing.insertSndngMail(mail(), RECORD_BODY), "메일이 발송됐으면 기록 파일 저장 실패로 발송 실패를 돌려주면 안 된다.");
		assertEquals(1, sentBodies.size());
		assertTrue(updatedCodes.isEmpty(), "발송결과코드는 요청(R)으로 남는다.");
	}

	@Test
	void defaultMethodRecordsTheSameBody() {
		assertTrue(service(true).insertSndngMail(mail()));

		assertEquals(Arrays.asList(REAL_BODY), insertedBodies, "일반 메일은 종전대로 보낸 본문을 기록한다.");
		assertEquals(Arrays.asList(REAL_BODY), sentBodies);
	}
}
