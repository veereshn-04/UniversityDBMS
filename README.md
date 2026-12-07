# UniversityOpsDB

A realistic **university operations database** for **SQL Server (T-SQL)**: a constraint-protected schema, deterministic university-scale synthetic data, workload-driven indexing, reusable views and inline table-valued functions, and transactional stored procedures that enforce real academic rules (prerequisites, seat capacity, credit cap, fee holds, timetable clashes).

Everything is plain T-SQL in five scripts. Run them in order in SQL Server Management Studio (SSMS).

---

## Table of contents

- [Highlights](#highlights)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Repository layout](#repository-layout)
- [Data model](#data-model)
- [Synthetic data](#synthetic-data)
- [Business rules implemented](#business-rules-implemented)
- [Indexing and performance](#indexing-and-performance)
- [SQL objects](#sql-objects)
- [Analytics queries](#analytics-queries)
- [Trying it out](#trying-it-out)
- [Configuring policy](#configuring-policy)
- [Design decisions](#design-decisions)
- [Limitations](#limitations)
- [Future work](#future-work)
- [Author](#author)

---

## Highlights

- **13 normalized tables** with primary keys, foreign keys, UNIQUE and CHECK constraints, and default audit timestamps.
- **Integrity in the database, not just in code:** one enrollment per student per section, one attendance record per session, finished enrollments must carry a complete grade, only one current term, no exact room or faculty double-booking.
- **Deterministic, set-based seed data** (about 2,400 students, 20,000 enrollments, 250,000 attendance rows). No cursors, no `WHILE` loops, no `NEWID()`; the same data on every run.
- **Built-in verification queries** that prove zero prerequisite violations, zero over-capacity sections and consistent grades.
- **Workload-driven indexes** (covering and foreign-key indexes) with a documented before/after measurement process, plus SARGable query rewrites.
- **5 views, 2 inline table-valued functions, 1 table type, 4 stored procedures** and an audit trigger.
- **Safe concurrency:** the enrollment procedure locks the section row so two students cannot take the last seat.
- **Policy as data:** grade scale, assessment weights and academic-standing rules live in tables, so changing policy is an `UPDATE`, not a code change.
- **Analytics** using CTEs and window functions (`DENSE_RANK`, `LAG`, `ROW_NUMBER`, running totals, interval-overlap self-join).

## Requirements

| Item | Requirement |
| --- | --- |
| Database engine | SQL Server 2016 SP1 or later (Express edition is fine) |
| Tool | SQL Server Management Studio (SSMS) or Azure Data Studio |
| Permissions | Rights to create a database (the script creates `UniversityOpsDB`) |
| Disk | Well under 1 GB; Express limit is 10 GB per database |

The scripts use `DROP TABLE IF EXISTS` and `CREATE OR ALTER` (SQL Server 2016 SP1+) and `THROW` (SQL Server 2012+).

## Quick start

1. Clone the repository and open the scripts in SSMS.
2. Run the scripts **in this order**, each as a whole script (F5):

   | Step | Script | What it does |
   | --- | --- | --- |
   | 1 | `01_schema.sql` | Creates the database, tables, constraints, unique indexes, trigger and policy tables. Safe to re-run (it recreates the tables). |
   | 2 | `02_seed_data.sql` | Generates all data in one transaction and prints verification results. Takes roughly a minute on a laptop. |
   | 3 | `05_analytics_and_edge_cases.sql` (Part A only) | Optional but recommended: baseline performance measurements **before** indexing. |
   | 4 | `03_indexes.sql` | Adds the indexes and refreshes statistics. |
   | 5 | `04_views_and_programmability.sql` | Creates views, functions, the table type and stored procedures. |
   | 6 | `05_analytics_and_edge_cases.sql` | Analytics, procedure demos, and data-quality checks. |

3. After step 2, every row in the verification output for the "bad state" checks should show **0**.

> To reset everything at any time, re-run `01_schema.sql` and then `02_seed_data.sql`.

## Repository layout

```text
.
├── 01_schema.sql                         # Database, tables, constraints, trigger, policy tables
├── 02_seed_data.sql                      # Deterministic synthetic data + verification queries
├── 03_indexes.sql                        # Covering / foreign-key indexes
├── 04_views_and_programmability.sql      # Views, inline TVFs, table type, stored procedures
├── 05_analytics_and_edge_cases.sql       # Performance baseline, analytics, demos, data-quality checks
└── README.md
```

## Data model

```mermaid
erDiagram
    Departments ||--o{ Programs : has
    Departments ||--o{ Courses : offers
    Departments ||--o{ Faculty : employs
    Programs ||--o{ Students : enrolls
    Courses ||--o{ CoursePrerequisites : "course"
    Courses ||--o{ CoursePrerequisites : "prerequisite"
    Courses ||--o{ ClassSections : "taught as"
    Terms ||--o{ ClassSections : schedules
    Faculty ||--o{ ClassSections : teaches
    Students ||--o{ Enrollments : takes
    ClassSections ||--o{ Enrollments : contains
    Enrollments ||--o{ AttendanceRecords : "has sessions"
    Enrollments ||--o{ AssessmentScores : "has marks"
    GradeWeights ||--o{ AssessmentScores : weights
    Students ||--o{ FeeAccounts : owes
    Terms ||--o{ FeeAccounts : bills
```

### Tables

| Group | Table | Purpose |
| --- | --- | --- |
| Policy / reference | `GradeScale` | Score to letter grade and grade point on a 10-point scale (pass mark 40) |
| | `GradeWeights` | Assessment components, weights and maximum marks (Midterm 20, Lab 20, Project 20, Final 40) |
| | `StandingRules` | CGPA bands for academic standing |
| Academic structure | `Departments` | Academic departments |
| | `Programs` | Degree programs per department |
| | `Terms` | Semesters; a filtered unique index allows only one current term |
| | `Courses` | Courses with credits and type |
| | `CoursePrerequisites` | Self-referencing course-to-prerequisite relationship |
| | `ClassSections` | A course taught in a term by a faculty member, with capacity, room and time |
| People | `Faculty` | Instructors |
| | `Students` | Students with unique roll number and status |
| Transactional | `Enrollments` | Student-in-section with status and grade |
| | `AttendanceRecords` | One row per enrollment per session (P, A, E, L) |
| | `AssessmentScores` | Marks per enrollment per component |
| | `FeeAccounts` | Fees due and paid per student per term |
| | `EnrollmentAudit` | Status-change history written by a trigger |

### Constraint examples

- `UNIQUE (StudentId, SectionId)` on `Enrollments`: one enrollment per student per section.
- `UNIQUE (EnrollmentId, SessionDate)` on `AttendanceRecords`: no duplicate attendance.
- `CHECK (MarksObtained >= 0 AND MarksObtained <= MaxMarks)` on `AssessmentScores`.
- `CHECK (EndDate > StartDate)` on `Terms`; `CHECK (EndTime > StartTime)` on `ClassSections`.
- `CHECK` that a `Completed` or `Failed` enrollment must have `FinalScore`, `GradePoint` and `LetterGrade`.
- Unique indexes on `(TermId, RoomCode, DayOfWeek, StartTime)` and `(TermId, FacultyId, DayOfWeek, StartTime)` block exact-slot double booking.
- `UX_Terms_OneCurrent`: a filtered unique index so at most one term has `IsCurrent = 1`.

## Synthetic data

The seed script builds data with set-based T-SQL only. Pseudo-random values come from `ABS(CHECKSUM(...))`, so every run produces **identical** data.

| Item | Approximate size |
| --- | --- |
| Departments / programs / terms | 8 / 8 / 6 (Spring 2024 to Fall 2026) |
| Courses | 96 (3 levels x 4 courses x 8 departments) with a prerequisite chain |
| Faculty | 160 |
| Students | 2,400 in three admission cohorts |
| Class sections | about 590 |
| Enrollments | about 20,800 |
| Attendance records | about 250,000 |
| Assessment scores | about 74,000 |
| Fee accounts | 10,400 |

Run `02_seed_data.sql` to see the exact counts for your database.

**How the data stays realistic and consistent**

- Level-2 courses require level-1 courses, and level-3 courses require level-2 courses. Students take two courses per term, so every enrollment happens after its prerequisites are completed.
- Each department's cohort is spread across three sections (capacity 50), so sections are busy but never over capacity.
- Timetable slots are assigned so no room, instructor or student has a time clash.
- Each final score equals the weighted sum of its component marks.

**Planted edge cases:** students with chronically low attendance, failed level-3 courses with retakes in the following term, dropped enrollments, unpaid fees (registration holds), suspended students, and an in-progress current term with partial marks.

**Verification queries** at the end of `02_seed_data.sql` report over-capacity sections, prerequisite violations and score/component mismatches. All must be 0.

## Business rules implemented

| Rule | Where it is enforced |
| --- | --- |
| Student must be Active | `usp_EnrollStudent` |
| Registration only for the current term | `usp_EnrollStudent` |
| No duplicate enrollment, no re-taking a passed course | `usp_EnrollStudent`, unique constraint |
| Seat capacity | `usp_EnrollStudent` (row lock on the section) |
| Credit cap per term (default 15) | `usp_EnrollStudent` (`@MaxCredits` parameter) |
| Prerequisites must be passed | `usp_EnrollStudent` |
| Unpaid fees from earlier terms block registration | `usp_EnrollStudent`, `vw_StudentFeeHold` |
| Student timetable clash | `usp_EnrollStudent` |
| Faculty and room overlap | `usp_CreateSection`, plus unique indexes for exact slots |
| Attendance cutoff (70%) | `fn_GetAtRiskAttendance(@TermId, @MinAttendancePct)` |
| Pass mark 40 out of 100 | `GradeScale` (grades below 40 are F) |
| Weighted grading | `GradeWeights` and `usp_FinalizeCourseGrades` |
| Academic standing | `StandingRules` |
| Status change history | Trigger `trg_Enrollments_StatusAudit` |

## Indexing and performance

Indexes in `03_indexes.sql` are chosen for the real queries (rosters, transcripts, attendance percentage, date-range reports, timetable by term, fee holds) and avoid duplicating indexes already created by constraints.

**How to measure before and after**

1. In SSMS enable **Include Actual Execution Plan** (Ctrl+M).
2. Run Part A of `05_analytics_and_edge_cases.sql` before running `03_indexes.sql`. It turns on `SET STATISTICS IO, TIME ON`. Record logical reads, CPU and elapsed time.
3. Run `03_indexes.sql`.
4. Run Part A again and compare the plans (scans versus seeks) and logical reads.

Part A also shows a **non-SARGable** filter (`YEAR(SessionDate) = 2026 AND MONTH(SessionDate) = 10`) next to its **SARGable** rewrite (`SessionDate >= '2026-10-01' AND SessionDate < '2026-11-01'`).

> Results depend on your hardware and cache state, so measure on your own machine rather than relying on fixed numbers.

## SQL objects

**Views**

| View | Purpose |
| --- | --- |
| `vw_SectionSeatAvailability` | Capacity, seated count and seats left per section |
| `vw_StudentCourseBest` | Best attempt per student per course (handles retakes) |
| `vw_StudentTermGPA` | Credit-weighted GPA per student per term |
| `vw_StudentAcademicSummary` | CGPA, earned credits, attendance percentage and standing per student |
| `vw_StudentFeeHold` | Students with unpaid fees from earlier terms |

**Inline table-valued functions**

| Function | Purpose |
| --- | --- |
| `fn_GetStudentTranscript(@StudentId)` | All non-dropped enrollments with grades |
| `fn_GetAtRiskAttendance(@TermId, @MinAttendancePct)` | Enrollments below the attendance cutoff |

**Stored procedures** (all use `SET XACT_ABORT ON`, `TRY/CATCH`, an explicit transaction and `THROW`)

| Procedure | Purpose |
| --- | --- |
| `usp_EnrollStudent` | Validates all rules, then enrolls (or re-activates a dropped enrollment) |
| `usp_RecordAttendanceBatch` | Records a whole class session in one call using a table-valued parameter (`dbo.AttendanceBatchType`); idempotent |
| `usp_FinalizeCourseGrades` | Computes weighted scores, letter grades and Completed/Failed status for a section |
| `usp_CreateSection` | Creates a section and rejects overlapping faculty or room bookings |

**Trigger:** `trg_Enrollments_StatusAudit` writes old and new status to `EnrollmentAudit` whenever `Enrollments.Status` changes.

## Analytics queries

Part B of `05_analytics_and_edge_cases.sql` includes:

- Top 5 students per program by CGPA with `DENSE_RANK`.
- Term-over-term GPA change with `LAG` and cumulative credits with a running `SUM`.
- Worst three attendance cases per course with `ROW_NUMBER` and a CTE.
- Students on probation or warning who also fall below the attendance cutoff.
- Grade distribution per course with conditional aggregation.
- Faculty pass-rate ranking with `GROUP BY`, `HAVING` and `RANK`.
- Timetable clash detector using a self-join and the interval-overlap condition.
- Fee-hold list and a student transcript via the inline function.

## Trying it out

Part C of `05_analytics_and_edge_cases.sql` runs edge-case demos; each failure is caught and displayed:

| Demo | Shows |
| --- | --- |
| C1 | Successful enrollment (re-activating a dropped enrollment) and the audit row |
| C2 | Prerequisite failure |
| C3 | Duplicate enrollment |
| C4 | Section full |
| C5 | Credit cap or another rule |
| C6 | Faculty clash on a new section |
| C7 | Batch attendance via a table-valued parameter (idempotent) |
| C8 | Finalizing grades: fails with missing components, then succeeds |

Part D runs data-quality checks that should all return 0 bad rows.

Examples:

```sql
-- A student's transcript
SELECT * FROM dbo.fn_GetStudentTranscript(1) ORDER BY TermId, CourseCode;

-- Students below the 70% attendance cutoff in the current term
SELECT TOP (20) * FROM dbo.fn_GetAtRiskAttendance(6, 70) ORDER BY AttendancePct;

-- Fullest sections this term
SELECT TOP (10) * FROM dbo.vw_SectionSeatAvailability WHERE TermId = 6 ORDER BY SeatsLeft;

-- Enroll a student (returns the new EnrollmentId through the OUTPUT parameter)
DECLARE @Enr BIGINT;
EXEC dbo.usp_EnrollStudent @StudentId = 1, @SectionId = 1, @EnrollmentId = @Enr OUTPUT;
```

## Configuring policy

Policy lives in tables, so you can adapt the system to another institution without editing code.

```sql
-- Change the minimum CGPA for the Academic Warning band
UPDATE dbo.StandingRules SET MinCGPA = 5.5 WHERE Standing = 'Academic Warning';

-- Change the pass mark: edit the grade bands in dbo.GradeScale
SELECT * FROM dbo.GradeScale ORDER BY MinScore DESC;

-- Use a different attendance cutoff: pass it as a parameter
SELECT * FROM dbo.fn_GetAtRiskAttendance(6, 75);

-- Use a different credit cap
EXEC dbo.usp_EnrollStudent @StudentId = 1, @SectionId = 1, @MaxCredits = 18;
```

The defaults assume a 10-point CGPA scale, a pass mark of 40 out of 100, a 70% attendance cutoff, and a minimum CGPA of 5.0. Adjust them to your institution's rules.

## Design decisions

- **Rules in the database.** Constraints and procedures guarantee correctness for any client.
- **Surrogate identity keys plus UNIQUE natural keys** (roll number, course code, employee code).
- **Inline table-valued functions instead of scalar functions** so the optimizer can use indexes.
- **Set-based everything.** No cursors or row-by-row loops in seeding, reporting or grading.
- **Covering indexes with `INCLUDE`** for the heaviest read paths, accepting some write cost.
- **Audit by trigger** with no foreign keys on the audit table so history survives deletes.
- **One-call batch operations** (table-valued parameter for attendance) to avoid N+1 round trips.

## Limitations

- Seat capacity, prerequisite and fee-hold rules are enforced by the stored procedures, not by constraints (a `CHECK` cannot count rows in another table). Direct `INSERT` statements into `Enrollments` bypass them; in production, grant `EXECUTE` on the procedures instead of table access.
- Simplified model: one B.Tech program per department, no electives, a simple fee model, and only a few rooms per term in the seed data.
- The minimum CGPA (5.0), credit cap (15) and other thresholds are assumptions; adjust them to your institution.
- Developed and demonstrated on a single instance; not load-tested.

## Future work

- Temporal tables (`SYSTEM_VERSIONING`) for automatic history on students and enrollments.
- Database roles and row-level security (faculty see only their own sections).
- Query Store to track plan regressions over time.
- Columnstore index or partitioning on `AttendanceRecords` for large-scale analytics.
- Automated tests for procedures (for example with tSQLt).
- Backup and maintenance plan (index rebuilds, statistics).
- A simple front end or Power BI report over the views.

## Author

Your Name · [GitHub profile](https://github.com/your-username)

## License

Add the license of your choice (for example MIT) as a `LICENSE` file.