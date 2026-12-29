package egovframework.com.uat.uia.service.impl;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

import java.util.HashMap;
import java.util.Map;

import org.apache.ibatis.session.SqlSessionFactory;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.test.context.ContextConfiguration;

import egovframework.com.cop.scope.OwnerScopedListMapperTest;
import egovframework.com.test.EgovTestAbstractDAO;

/**
 * 2026.12.10 KISA 보안취약점 조치(KVE-2026-3639) - 임시 비밀번호 발급 내역 SQL 을 실제 DB 로 확인한다.
 * DB 연결 수를 늘리지 않도록 OwnerScopedListMapperTest 의 컨텍스트를 함께 쓴다.
 */
@ContextConfiguration(classes = { EgovTestAbstractDAO.class, OwnerScopedListMapperTest.class, })
public class TmprPasswordMapperTest extends EgovTestAbstractDAO {

	@Autowired
	private SqlSessionFactory sqlSessionFactory;

	private Map<String, Object> key(String userSe, String id) {
		Map<String, Object> key = new HashMap<>();
		key.put("userSe", userSe);
		key.put("id", id);
		return key;
	}

	@Test
	void issuedPasswordIsStoredPerUserTypeAndId() {
		LoginDAO loginDAO = new LoginDAO();
		loginDAO.setSqlSessionFactory(sqlSessionFactory);

		assertNull(loginDAO.selectTmprPassword(key("GNR", "tmprtest01")));

		Map<String, Object> issued = key("GNR", "tmprtest01");
		issued.put("password", "encrypted-temp-password");
		issued.put("issuPnttm", "20261210120000");
		issued.put("expirePnttm", "20261210123000");
		loginDAO.insertTmprPassword(issued);

		Map<?, ?> found = loginDAO.selectTmprPassword(key("GNR", "tmprtest01"));
		assertEquals("encrypted-temp-password", found.get("password"));
		assertEquals("20261210123000", found.get("expirePnttm"));
		assertNull(loginDAO.selectTmprPassword(key("ENT", "tmprtest01")), "사용자 구분이 다르면 다른 계정이다.");
		assertNull(loginDAO.selectTmprPassword(key("GNR", "tmprtest02")));

		loginDAO.deleteTmprPassword(key("GNR", "tmprtest01"));
		assertNull(loginDAO.selectTmprPassword(key("GNR", "tmprtest01")));
	}
}
