package egovframework.com.uss.ion.mtg.service;

import java.util.List;

import egovframework.com.cmm.ComDefaultVO;
import lombok.Getter;
import lombok.Setter;

/**
 * 개요
 * - 회의실예약에 대한 Vo 클래스를 정의한다.
 *
 * 상세내용
 * - 회의실예약의 예약ID,회의실코드,회의제목,예약자ID,예약시작시간,예약종료시간 및 목록 항목을 관리한다.
 * @author 이용
 * @version 1.0
 * @created 06-15-2010 오후 2:08:56
 */
@Getter
@Setter
public class MtgPlaceResveVO extends ComDefaultVO {

	private static final long serialVersionUID = 1L;

	/** 예약ID */
	private String resveId;

	/** 회의실코드 */
	private String mtgPlaceId;

	/** 회의제목 */
	private String mtgSj;

	/** 예약자ID */
	private String resveManId;

	/** 예약일자 */
	private String resveDe;

	/** 예약시작시간 */
	private String resveBeginTm;

	/** 예약종료시간 */
	private String resveEndTm;

	/** 참석인원 */
	private int atndncNmpr;

	/** 회의내용 */
	private String mtgCn;


	/** 최초등록자ID */
	private String frstRegisterId;

	/** 최초등록시점 */
	private String frstRegisterPnttm;

	/** 최종수정자ID */
	private String lastUpdusrId;

	/** 최종수정시점 */
	private String lastUpdusrPnttm;

	/** 예약 목록 */
	private List<MtgPlaceResveVO> mtgPlaceResveList;
}
