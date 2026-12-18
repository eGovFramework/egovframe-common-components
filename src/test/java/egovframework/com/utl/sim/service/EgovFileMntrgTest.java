package egovframework.com.utl.sim.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.util.FileSystemUtils;

import egovframework.com.cmm.service.EgovProperties;

/**
 * 감시 시작 시점의 목록과 주기 점검의 목록이 모두 Globals.fileStorePath 아래 같은 폴더에서 나오는지 확인한다.
 */
class EgovFileMntrgTest {

	private final String name = "mntrgTest" + System.nanoTime();
	private final File dir = new File(EgovProperties.getProperty("Globals.fileStorePath"), name);

	@TempDir
	Path temp;

	@BeforeEach
	void createWatchedDir() throws IOException {
		Files.createDirectories(dir.toPath());
		Files.write(new File(dir, "old.txt").toPath(), "old".getBytes(StandardCharsets.UTF_8));
	}

	@AfterEach
	void deleteWatchedDir() {
		FileSystemUtils.deleteRecursively(dir);
	}

	@Test
	void watchesStoreDirectoryByName() throws IOException {
		assertWatches(name);
	}

	@Test
	void watchesStoreDirectoryByFullPath() throws IOException {
		assertWatches(dir.getAbsolutePath());
	}

	private void assertWatches(String target) throws IOException {
		File log = temp.resolve("mntrg.log").toFile();
		EgovFileMntrg mntrg = new EgovFileMntrg(target, log);

		// 변경이 없으면 최초 목록(ORI_)과 START 만 남아야 한다
		List<String> lines = Files.readAllLines(log.toPath());
		assertEquals(2, lines.size(), lines::toString);
		assertTrue(lines.get(0).startsWith("ORI_" + new File(dir, "old.txt").getAbsolutePath() + "$"), lines::toString);
		assertEquals("START", lines.get(1));

		Files.write(new File(dir, "new.txt").toPath(), "new".getBytes(StandardCharsets.UTF_8));
		mntrg.checkAndConfigure();

		lines = Files.readAllLines(log.toPath());
		assertEquals(3, lines.size(), lines::toString);
		assertTrue(lines.get(2).startsWith("NEW$" + new File(dir, "new.txt").getAbsolutePath() + "$"), lines::toString);
	}
}
