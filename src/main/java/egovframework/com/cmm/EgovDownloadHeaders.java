package egovframework.com.cmm;

import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

import jakarta.servlet.http.HttpServletResponse;

/** 첨부파일 다운로드에 사용할 미디어 유형과 파일명을 설정한다. */
public final class EgovDownloadHeaders {

	private EgovDownloadHeaders() {
	}

	public static void apply(HttpServletResponse response, String originalName) {
		String name = cleanName(originalName);
		response.setContentType(mediaType(name));
		response.setHeader("Content-Disposition", disposition(name));
	}

	public static void applyMailXml(HttpServletResponse response, String name) {
		response.setContentType("application/xml;charset=UTF-8");
		response.setHeader("Content-Disposition", disposition(cleanName(name)));
	}

	private static String cleanName(String name) {
		return name == null ? "" : name.replaceAll("\\p{Cntrl}", "").replace('/', '_').replace('\\', '_');
	}

	private static String mediaType(String name) {
		String lower = name.toLowerCase(Locale.ROOT);
		if (lower.endsWith(".pdf")) {
			return "application/pdf";
		}
		if (lower.endsWith(".jpg") || lower.endsWith(".jpeg")) {
			return "image/jpeg";
		}
		return "application/octet-stream";
	}

	private static String disposition(String name) {
		if (name.isBlank()) {
			return "attachment";
		}
		// RFC 6266 부록 D에 따라 일반 filename에는 퍼센트 인코딩을 사용하지 않는다.
		String fallback = name.replaceAll("[^a-zA-Z0-9._ -]+", "_");
		String header = "attachment; filename=\"" + fallback + "\"";
		if (fallback.equals(name)) {
			return header;
		}
		String encoded = URLEncoder.encode(name, StandardCharsets.UTF_8).replace("+", "%20").replace("*", "%2A");
		return header + "; filename*=UTF-8''" + encoded;
	}
}
