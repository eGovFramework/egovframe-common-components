package egovframework.com.cmm.service;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.lang.reflect.Proxy;
import java.util.HashMap;
import java.util.Map;

import org.junit.jupiter.api.Test;

import jakarta.servlet.http.HttpServletRequest;

class EgovFileMngUtilDownFileTest {

	@Test
	void resolveRequestAttribute_returnsValue_whenPresent() {
		HttpServletRequest request = stubRequest("downFile", "stored-name.dat");

		assertEquals("stored-name.dat", EgovFileMngUtil.resolveRequestAttribute(request, "downFile"));
	}

	@Test
	void resolveRequestAttribute_returnsEmptyString_whenAbsent() {
		HttpServletRequest request = stubRequest();

		assertEquals("", EgovFileMngUtil.resolveRequestAttribute(request, "downFile"));
	}

	// -----------------------------------------------------------------------
	// 헬퍼: JDK Proxy 기반 HttpServletRequest 스텁 (Servlet 5.0 호환)
	// getAttribute(name)만 구현하고 나머지는 null 반환
	// -----------------------------------------------------------------------
	private static HttpServletRequest stubRequest(String... attributePairs) {
		Map<String, String> attributes = new HashMap<>();
		for (int i = 0; i + 1 < attributePairs.length; i += 2) {
			attributes.put(attributePairs[i], attributePairs[i + 1]);
		}
		return (HttpServletRequest) Proxy.newProxyInstance(Thread.currentThread().getContextClassLoader(),
				new Class<?>[] { HttpServletRequest.class }, (proxy, method, args) -> {
					if ("getAttribute".equals(method.getName())) {
						return attributes.get((String) args[0]);
					}
					return null;
				});
	}
}
