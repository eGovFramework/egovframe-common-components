package egovframework.com.dam.spe.spe.web;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import org.apache.ibatis.builder.xml.XMLMapperBuilder;
import org.apache.ibatis.mapping.BoundSql;
import org.apache.ibatis.session.Configuration;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

import egovframework.com.dam.spe.spe.service.KnoSpecialist;

/**
 * 등급(EXPERT_GRAD)은 COMTNDAMPRO 의 PK 라서, 수정할 때 수정 전 등급과 새 등급이 모두 필요하다.
 * 화면은 수정 전 등급을 appTypeCd, 새 등급을 appTypeNm 으로 보내고 매퍼도 같은 이름으로 받아야 한다.
 */
@DisplayName("지식전문가 등급 수정")
class EgovKnoSpecialistModifyGradeTest {

	private static final Path MAPPER_DIR = Paths.get("src/main/resources/egovframework/mapper/com/dam/spe/spe");

	private static final Path MODIFY_JSP = Paths
			.get("src/main/webapp/WEB-INF/jsp/egovframework/com/dam/spe/spe/EgovComDamSpecialistModify.jsp");

	private static final Pattern SET_GRADE = Pattern.compile("SET\\s+EXPERT_GRAD\\s*=\\s*\\?");

	private static final Pattern WHERE_GRADE = Pattern.compile("WHERE\\s.*EXPERT_GRAD\\s*=\\s*\\?", Pattern.DOTALL);

	@ParameterizedTest(name = "{0}")
	@ValueSource(strings = { "mysql", "maria", "oracle", "postgres", "cubrid", "tibero", "altibase", "goldilocks" })
	@DisplayName("매퍼는 수정 전 등급의 행을 찾아 새 등급으로 바꾼다")
	void mapperFindsOldGradeAndSetsNewGrade(String dbType) throws IOException {
		BoundSql boundSql = updateSql(dbType);

		assertEquals("appTypeNm", parameterAt(boundSql, SET_GRADE), "SET 절 등급");
		assertEquals("appTypeCd", parameterAt(boundSql, WHERE_GRADE), "WHERE 절 등급");
	}

	@Test
	@DisplayName("수정 화면은 수정 전 등급과 새 등급을 함께 보낸다")
	void modifyFormSendsOldAndNewGrade() throws IOException {
		String jsp = Files.readString(MODIFY_JSP, StandardCharsets.UTF_8);

		assertTrue(jsp.contains("<form:hidden path=\"appTypeCd\"/>"), "수정 전 등급(appTypeCd)");
		assertTrue(jsp.contains("<select name=\"appTypeNm\""), "새 등급(appTypeNm)");
	}

	private static BoundSql updateSql(String dbType) throws IOException {
		Path mapper = MAPPER_DIR.resolve("EgovDamKnoSpecialistList_SQL_" + dbType + ".xml");
		Configuration configuration = new Configuration();
		try (InputStream input = Files.newInputStream(mapper)) {
			new XMLMapperBuilder(input, configuration, mapper.toString(), configuration.getSqlFragments()).parse();
		}
		return configuration.getMappedStatement("KnoSpecialistDAO.updateKnoSpecialist")
				.getBoundSql(new KnoSpecialist());
	}

	/** pattern 이 끝나는 자리의 ? 에 들어가는 속성 이름. 조건이 없으면 "(없음)". */
	private static String parameterAt(BoundSql boundSql, Pattern pattern) {
		Matcher matcher = pattern.matcher(boundSql.getSql());
		if (!matcher.find()) {
			return "(없음)";
		}
		long index = boundSql.getSql().substring(0, matcher.end()).chars().filter(c -> c == '?').count() - 1;
		return boundSql.getParameterMappings().get((int) index).getProperty();
	}

}
