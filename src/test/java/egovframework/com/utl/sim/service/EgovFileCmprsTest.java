package egovframework.com.utl.sim.service;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import egovframework.com.cmm.service.EgovProperties;

class EgovFileCmprsTest {

	private static final byte[] CONTENT = "content".getBytes(StandardCharsets.UTF_8);

	@TempDir
	Path temp;

	@Test
	void extractsEmptyDirectoryIntoTarget() throws Exception {
		Path target = temp.resolve("result");

		assertTrue(EgovFileCmprs.decmprsFile(zip("empty/nested/", "dir/", "dir/a.txt"), target.toString()));

		assertTrue(Files.isDirectory(target.resolve("empty/nested")), "빈 폴더가 대상 폴더 안에 생겨야 한다");
		assertArrayEquals(CONTENT, Files.readAllBytes(target.resolve("dir/a.txt")));
		// 저장 폴더 아래에 절대 경로가 한 번 더 붙은 폴더가 생기면 안 된다
		assertFalse(new File(EgovProperties.getProperty("Globals.fileStorePath") + File.separator + target.toAbsolutePath()).exists());
	}

	@Test
	void doesNotExtractDirectoryOutsideTarget() throws Exception {
		Path target = temp.resolve("result");

		EgovFileCmprs.decmprsFile(zip("../outside/"), target.toString());

		assertFalse(Files.exists(temp.resolve("outside")));
	}

	private String zip(String... names) throws IOException {
		Path zip = temp.resolve("sample.zip");
		try (ZipOutputStream out = new ZipOutputStream(Files.newOutputStream(zip))) {
			for (String name : names) {
				out.putNextEntry(new ZipEntry(name));
				if (!name.endsWith("/")) {
					out.write(CONTENT);
				}
				out.closeEntry();
			}
		}
		return zip.toString();
	}
}
