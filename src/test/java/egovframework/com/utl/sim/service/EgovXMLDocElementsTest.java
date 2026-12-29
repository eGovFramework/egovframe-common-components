package egovframework.com.utl.sim.service;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.Map;

import org.egovframe.rte.fdl.cmmn.exception.BaseRuntimeException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import noNamespace.SndngMailDocument;

/**
 * 2026.12.10 메일 발송요청 XML 저장·읽기 검증.
 *
 * <p>sndng-mail-1.0.jar 의 XMLBeans 생성 클래스가 현재 XMLBeans 에서 변환되지 않아 비밀번호 찾기 등 메일 발송이
 * ClassCastException 으로 끝나던 결함의 회귀 테스트다.</p>
 */
class EgovXMLDocElementsTest {

	@TempDir
	Path dir;

	private Map<String, String> mail(String body) {
		Map<String, String> mail = new LinkedHashMap<>();
		mail.put("mssageId", "MAILMSG_000000000001");
		mail.put("dsptchPerson", "webmaster");
		mail.put("recptnPerson", "user@example.com");
		mail.put("sj", "[행정안전부] 임시 비밀번호를 발송했습니다.");
		mail.put("emailCn", body);
		mail.put("sndngResultCode", "R");
		mail.put("orignlFileList", "");
		mail.put("streFileList", null);
		return mail;
	}

	@Test
	void generatedClassWorksOnXmlBeans26() {
		// XMLBeans 2.6.0 (4.2 기반) 에서는 sndng-mail-1.0.jar 의 생성 클래스가 동작한다.
		// XMLBeans 3 이상에서는 ClassCastException 이 나므로, 버전을 올려도 되도록 저장·조회는
		// 생성 클래스를 거치지 않는 writeElementsToXML / readElementsFromXML 을 쓴다.
		assertDoesNotThrow(() -> {
			SndngMailDocument mailDoc = (SndngMailDocument) SndngMailDocument.Factory.newInstance();
			mailDoc.addNewSndngMail();
		});
	}

	@Test
	void writtenFileIsReadBackWithSameValues() throws Exception {
		String body = "한글 본문 <b>태그</b> & 기호 \"따옴표\"\r\n둘째 줄\u0001 끝";
		File xmlFile = dir.resolve("sub").resolve("MAILMSG_000000000001.xml").toFile();

		assertTrue(EgovXMLDoc.writeElementsToXML("sndngMail", mail(body), xmlFile));

		String text = new String(Files.readAllBytes(xmlFile.toPath()), StandardCharsets.UTF_8);
		assertTrue(text.contains("<sndngMail>") && text.contains("&lt;b&gt;태그&lt;/b&gt; &amp; 기호"), text);

		Map<String, String> read = EgovXMLDoc.readElementsFromXML(xmlFile);
		assertEquals(new ArrayList<>(mail(body).keySet()), new ArrayList<>(read.keySet()), "요소 순서는 스키마와 같아야 한다.");
		assertEquals("MAILMSG_000000000001", read.get("mssageId"));
		assertEquals("한글 본문 <b>태그</b> & 기호 \"따옴표\"\r\n둘째 줄 끝", read.get("emailCn"), "XML 에 쓸 수 없는 문자만 빠진다.");
		assertEquals("", read.get("streFileList"));
	}

	@Test
	void missingFileReturnsNull() {
		assertNull(EgovXMLDoc.readElementsFromXML(dir.resolve("none.xml").toFile()));
	}

	@Test
	void doctypeIsRejected() throws Exception {
		File xmlFile = dir.resolve("xxe.xml").toFile();
		Files.write(xmlFile.toPath(), ("<?xml version=\"1.0\"?><!DOCTYPE sndngMail [<!ENTITY x \"y\">]>"
				+ "<sndngMail><mssageId>&x;</mssageId></sndngMail>").getBytes(StandardCharsets.UTF_8));

		assertThrows(BaseRuntimeException.class, () -> EgovXMLDoc.readElementsFromXML(xmlFile));
	}
}
