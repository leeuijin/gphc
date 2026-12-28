# gphc

Readme.txt

Greenplum GPCC에서 가장 아쉬운 부분이 있어 다음과 같은 기능을 포함한 gphc 프로그램을 작성해보았습니다.

1. 특정 테아블용량 예측부분이나 과거 대비 세션수, 쿼리건수, 데이터베이스 크기, 디스크 여유, 쿼리 최장 실행 시간 , 평균 처리 시간, 액티브 세션 등 과거 점검 데이터와 비교해 보고 싶었습니다.
2. 데이터베이스 별로 과거 크기와 현재 크기의 차이를 확인하고 30일 후, 90후 용량 예측을 확인합니다.
3. 트랜젝션 락이 많이 발생되는 특정 테이블의 리스트를 작성합니다.
4. 실행시간 기준으로 톱10 쿼리를 리스트를 작성합니다.
5. 엑세스 건수/누적 실행 시간 기준으로 톱10 엑세스 쿼리 리스트를 작성합니다.
6. pg_log 파일도 분석을 진행하여 어떤 문제인지 해당 로그를 취합하여 근거 형태로 보여줍니다.

해당 프로그램은 원격지의 linux 서버 또는 Master 노드에서 실행 가능합니다.

# 실행방법 
tar -xvf gphc.tar \
cd gphc \
./conf/gphc.conf 수정 

# 실행옵션
$gphc % ./gphc.sh --help \
사용법: ./gphc.sh [옵션] \
  --config <파일>      설정 파일 (기본: conf/gphc.conf) \
  --profile <p>       daily | weekly | monthly (기본 daily) \
  --only <이름>        실행할 항목/카테고리 (예: cluster, storage.disk_free). 여러 번/콤마 지정 가능 \
  --exclude <이름>     제외할 항목/카테고리 \
  --list               점검 항목 목록 \
  --no-store           DB 적재 안 함 (파일만 저장) \
  --load-pending       미적재 결과 파일만 DB 에 적재 \
  --gpcc-discover      GPCC 이력 DB 스키마 진단 출력 \
  --history            점검 이력 화면(OUTPUT_DIR/index.html) 재생성 \
  -v, --verbose        상세 로그 \
  -h, --help           도움말 \

실행 예) \
./gphc.sh --profile daily (기본 daily) \
./gphc.sh --profile weekly (기본 daily) \
./gphc.sh --profile monthly (기본 daily) \
 
결과 확인 \

$gphc % ./gphc.sh --profile daily \
2026-12-28 16:18:39 INFO GPDB 6.32.1 / profile=daily 점검 시작 \
종합 CRIT | CRIT 1 / ERROR 0 / WARN 3 / OK 15 / SKIP 0 \
리포트: /gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.html \
        /gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.txt \
이력:   /gphc/./output/index.html \

/gphc/./output/2026-12-28/healthcheck_daily_161839_25648/report.html 을 그대로 카피하여 브라우져에 붙여넣기 \


<img width="1717" height="1406" alt="01_스크린샷_점검결과" src="https://github.com/user-attachments/assets/edcdf0a2-7c8d-4035-8c15-94af5650bbae" />
<img width="1721" height="826" alt="07_스크린샷_Top10_엑세스빈도_실행시간순_테이블" src="https://github.com/user-attachments/assets/8a4ec778-17f0-4aa7-9e6f-fc4e074fd66b" />
<img width="1714" height="956" alt="06_스크린샷_Top10_쿼리_실행시간기준" src="https://github.com/user-attachments/assets/1216b83a-59ec-40c8-afcd-dc12d5ce4fb3" />
<img width="1719" height="811" alt="05_스크린샷_Top10_락유발쿼리" src="https://github.com/user-attachments/assets/4558569b-98df-43ab-9dbe-2da5222a36c8" />
<img width="1719" height="857" alt="04_스크린샷_용량예측" src="https://github.com/user-attachments/assets/46c37dcf-c1a7-413e-be19-97f4d2390c47" />
<img width="1720" height="977" alt="03_스크린샷_이전점검대비비교" src="https://github.com/user-attachments/assets/2b311086-ab31-4291-88bb-222947940e7f" />
<img width="1721" height="854" alt="02_스크린샷_조치권고" src="https://github.com/user-attachments/assets/05b3a2b3-16fd-4402-83f6-8f8b2d83af56" />


