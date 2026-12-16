package egovframework.com.utl.sim.service;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Arrays;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.util.FileSystemUtils;

import egovframework.com.cmm.service.EgovProperties;

class EgovFileStorePathTest {

	private final File store = new File(EgovProperties.getProperty("Globals.fileStorePath"));
	private final String name = "storePathTest" + System.nanoTime();

	@BeforeEach
	void createStore() throws IOException {
		Files.createDirectories(store.toPath());
	}

	@AfterEach
	void deleteCreated() {
		for (File dir : new File[] { store, store.getAbsoluteFile().getParentFile() }) {
			for (File file : dir.listFiles((d, n) -> n.contains(name))) {
				FileSystemUtils.deleteRecursively(file);
			}
		}
	}

	@Test
	void createNewFile_createsInStorePath() {
		EgovFileTool.createNewFile(null, name);

		assertTrue(new File(store, name).isFile());
	}

	@Test
	void createNewDirectory_createsInStorePath() {
		EgovFileTool.createNewDirectory(name);

		assertTrue(new File(store, name).isDirectory());
	}

	@Test
	void createDirectories_createsInStorePath() {
		EgovFileTool.createDirectories(name + "/sub");

		assertTrue(new File(store, name + "/sub").isDirectory());
	}

	@Test
	void parsFileByChar_readsFromStorePath() throws Exception {
		Files.write(new File(store, name).toPath(), "a,b".getBytes(StandardCharsets.UTF_8));

		assertEquals(Arrays.asList(Arrays.asList("a", "b")), EgovFileTool.parsFileByChar(null, name, ",", 2));
		assertEquals(Arrays.asList(Arrays.asList("a", "b")), new EgovFileToolBean().parsFileByChar(null, name, ",", 2));
	}

	@Test
	void encryptFileAndDecryptFile_useStorePath() throws IOException {
		byte[] content = "content".getBytes(StandardCharsets.UTF_8);
		Files.write(new File(store, name).toPath(), content);

		assertTrue(EgovFileScrty.encryptFile(name, name + ".enc"));
		assertTrue(EgovFileScrty.decryptFile(name + ".enc", name + ".dec"));
		assertArrayEquals(content, Files.readAllBytes(new File(store, name + ".dec").toPath()));
	}
}
