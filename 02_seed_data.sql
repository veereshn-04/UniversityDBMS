/* =====================================================================
   02_seed_data.sql  -  deterministic, set-based synthetic data
   Scale produced:
     8 departments / 8 programs / 6 terms / 96 courses (+prereq chain)
     160 faculty / 2,400 students (3 cohorts)
     ~190 sections per term-peak, ~20k enrollments, ~230k attendance rows,
     ~70k assessment rows, ~10k fee rows
   Deterministic: same data on every run (CHECKSUM of ids, no NEWID()).
   Re-runnable: wipes the data tables first. Wrapped in ONE transaction.
   Built-in realism rules:
     * Course levels 1-3 per dept; level-N course requires level-(N-1) course
     * Students take 2 courses/term; every enrolment respects prerequisites
     * ~8% of Level-3 attempts in Spring 2026 are FAILED -> retake in Fall 2026
     * ~1 in 13 students has chronic low attendance (< 70%, the university cutoff)
     * Some students owe fees; a few Fall-2026 enrolments are Dropped
   ===================================================================== */
USE UniversityOpsDB;
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRANSACTION;

/* ---------- 0. wipe (children first) ---------- */
DELETE FROM dbo.EnrollmentAudit;
DELETE FROM dbo.AssessmentScores;
DELETE FROM dbo.AttendanceRecords;
DELETE FROM dbo.Enrollments;
DELETE FROM dbo.FeeAccounts;
DELETE FROM dbo.ClassSections;
DELETE FROM dbo.Students;
DELETE FROM dbo.Faculty;
DELETE FROM dbo.CoursePrerequisites;
DELETE FROM dbo.Courses;
DELETE FROM dbo.Programs;
DELETE FROM dbo.Terms;
DELETE FROM dbo.Departments;

DROP TABLE IF EXISTS #Nums, #FN, #LN, #Plan, #E;

/* ---------- helper sets ---------- */
CREATE TABLE #Nums (n INT NOT NULL PRIMARY KEY);
INSERT #Nums (n)
SELECT TOP (3000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL))
FROM sys.all_objects a CROSS JOIN sys.all_objects b;

CREATE TABLE #FN (i INT PRIMARY KEY, Name NVARCHAR(30) NOT NULL);
INSERT #FN VALUES
 (0,N'Aarav'),(1,N'Vivaan'),(2,N'Aditya'),(3,N'Arjun'),(4,N'Rohan'),(5,N'Ishaan'),(6,N'Kabir'),(7,N'Rahul'),
 (8,N'Karan'),(9,N'Siddharth'),(10,N'Ananya'),(11,N'Diya'),(12,N'Meera'),(13,N'Priya'),(14,N'Kavya'),
 (15,N'Sneha'),(16,N'Neha'),(17,N'Riya'),(18,N'Aditi'),(19,N'Pooja');

CREATE TABLE #LN (i INT PRIMARY KEY, Name NVARCHAR(30) NOT NULL);
INSERT #LN VALUES
 (0,N'Sharma'),(1,N'Verma'),(2,N'Iyer'),(3,N'Reddy'),(4,N'Nair'),(5,N'Patel'),(6,N'Gupta'),(7,N'Singh'),
 (8,N'Das'),(9,N'Kulkarni'),(10,N'Mehta'),(11,N'Joshi'),(12,N'Rao'),(13,N'Menon'),(14,N'Bose'),
 (15,N'Chopra'),(16,N'Malhotra'),(17,N'Pillai'),(18,N'Banerjee'),(19,N'Agarwal');

/* ---------- 1. departments / programs / terms ---------- */
SET IDENTITY_INSERT dbo.Departments ON;
INSERT dbo.Departments (DepartmentId, DeptCode, DeptName) VALUES
 (1,'CSE',N'Computer Science & Engineering'),
 (2,'ECE',N'Electronics & Communication Engineering'),
 (3,'MEC',N'Mechanical Engineering'),
 (4,'CIV',N'Civil Engineering'),
 (5,'EEE',N'Electrical Engineering'),
 (6,'CHE',N'Chemical Engineering'),
 (7,'ITE',N'Information Technology'),
 (8,'BIO',N'Biotechnology');
SET IDENTITY_INSERT dbo.Departments OFF;

SET IDENTITY_INSERT dbo.Programs ON;
INSERT dbo.Programs (ProgramId, DepartmentId, ProgramName, DegreeLevel, DurationTerms)
SELECT DepartmentId, DepartmentId, DeptName + N' (B.Tech)', 'BTech', 8 FROM dbo.Departments;
SET IDENTITY_INSERT dbo.Programs OFF;

SET IDENTITY_INSERT dbo.Terms ON;
INSERT dbo.Terms (TermId, TermName, StartDate, EndDate, IsCurrent) VALUES
 (1,'Spring 2024','2024-01-08','2024-05-17',0),
 (2,'Fall 2024',  '2024-08-05','2024-12-13',0),
 (3,'Spring 2025','2025-01-06','2025-05-16',0),
 (4,'Fall 2025',  '2025-08-04','2025-12-12',0),
 (5,'Spring 2026','2026-01-05','2026-05-15',0),
 (6,'Fall 2026',  '2026-08-03','2026-12-11',1);
SET IDENTITY_INSERT dbo.Terms OFF;

/* ---------- 2. courses: 12 per dept = 3 levels x 4 ---------- */
-- CourseId = (dept-1)*12 + (level-1)*4 + offset + 1 ; code e.g. CSE101..CSE104, CSE201.., CSE301..
SET IDENTITY_INSERT dbo.Courses ON;
INSERT dbo.Courses (CourseId, CourseCode, Title, DepartmentId, Credits, CourseType)
SELECT (d.DepartmentId-1)*12 + (l.n-1)*4 + o.n + 1,
       CONCAT(d.DeptCode, l.n*100 + o.n + 1),
       CONCAT(d.DeptName, N' - Level ', l.n, N' Course ', o.n + 1),
       d.DepartmentId,
       3 + (o.n % 2),
       CASE WHEN o.n = 3 THEN 'Lab' ELSE 'Core' END
FROM dbo.Departments d
CROSS JOIN (VALUES (1),(2),(3)) l(n)
CROSS JOIN (VALUES (0),(1),(2),(3)) o(n);
SET IDENTITY_INSERT dbo.Courses OFF;

-- level-2 course i requires level-1 course i ; level-3 requires level-2  (CourseId - 4, same dept)
INSERT dbo.CoursePrerequisites (CourseId, PrereqCourseId)
SELECT CourseId, CourseId - 4 FROM dbo.Courses WHERE (CourseId - 1) % 12 >= 4;

/* ---------- 3. faculty: 20 per dept (ids 1..160) ---------- */
SET IDENTITY_INSERT dbo.Faculty ON;
INSERT dbo.Faculty (FacultyId, EmployeeCode, FullName, Email, DepartmentId, Designation)
SELECT n.n,
       CONCAT('EMP', RIGHT(CONCAT('0000', n.n), 4)),
       CONCAT(f.Name, N' ', l.Name),
       CONCAT(LOWER(f.Name), '.', LOWER(l.Name), n.n, '@univ.edu'),
       (n.n - 1) / 20 + 1,
       CHOOSE(n.n % 4 + 1, 'Professor','Associate Professor','Assistant Professor','Lecturer')
FROM #Nums n
JOIN #FN f ON f.i = (n.n * 7) % 20
JOIN #LN l ON l.i = (n.n * 11) % 20
WHERE n.n <= 160;
SET IDENTITY_INSERT dbo.Faculty OFF;

/* ---------- 4. students: 2,400 in three cohorts ---------- */
-- 1-1000: admitted 2024 (Spring 2024 start) | 1001-1800: 2025 | 1801-2400: 2026
-- dept = (id-1) % 8 + 1  -> equal split per dept
SET IDENTITY_INSERT dbo.Students ON;
INSERT dbo.Students (StudentId, RollNo, FullName, Email, ProgramId, AdmissionYear, Status)
SELECT n.n,
       CONCAT(y.AdmYear, '-', d.DeptCode, '-', RIGHT(CONCAT('0000', n.n), 4)),
       CONCAT(f.Name, N' ', l.Name),
       CONCAT(LOWER(f.Name), '.', LOWER(l.Name), n.n, '@student.univ.edu'),
       d.DepartmentId,
       y.AdmYear,
       CASE WHEN n.n % 200 = 0 THEN 'Suspended' ELSE 'Active' END
FROM #Nums n
CROSS APPLY (SELECT AdmYear = CASE WHEN n.n <= 1000 THEN 2024 WHEN n.n <= 1800 THEN 2025 ELSE 2026 END) y
JOIN dbo.Departments d ON d.DepartmentId = (n.n - 1) % 8 + 1
JOIN #FN f ON f.i = (n.n * 7 + n.n / 20) % 20
JOIN #LN l ON l.i = (n.n * 11 + n.n / 7)  % 20
WHERE n.n <= 2400;
SET IDENTITY_INSERT dbo.Students OFF;

/* ---------- 5. enrolment plan (who takes which course in which term) ---------- */
-- k = student's term ordinal; level = (k+1)/2 ; half = (k-1)%2 ; offsets {2*half, 2*half+1}
-- => level-N courses are always taken after level-(N-1) is complete.
SELECT s.StudentId, t.TermId, c.CourseId,
       ((s.StudentId - 1) / 8) % 3 + 1                         AS SecNo,   -- spreads dept cohort over sections A/B/C
       lh.Lvl                                                  AS Lvl,
       CAST(0 AS BIT)                                          AS IsRetake,
       b.RawScore - CASE WHEN lh.Lvl = 3 THEN 10 ELSE 0 END    AS BaseScore  -- level-3 is tougher
INTO #Plan
FROM (SELECT StudentId, ProgramId AS DeptId,
             CASE AdmissionYear WHEN 2024 THEN 1 WHEN 2025 THEN 3 ELSE 5 END AS StartTerm
      FROM dbo.Students) s
JOIN dbo.Terms t ON t.TermId >= s.StartTerm
CROSS APPLY (SELECT K = t.TermId - s.StartTerm + 1) kk
CROSS APPLY (SELECT Lvl = (kk.K + 1) / 2, Half = (kk.K - 1) % 2) lh
CROSS JOIN (VALUES (0),(1)) j(J)
CROSS APPLY (SELECT CourseId = (s.DeptId - 1) * 12 + (lh.Lvl - 1) * 4 + lh.Half * 2 + j.J + 1) c
CROSS APPLY (SELECT RawScore = 40 + ABS(CHECKSUM(s.StudentId, 'ability')) % 46      -- student ability 0..45
                                  + ABS(CHECKSUM(s.StudentId, c.CourseId)) % 16) b;  -- course noise 0..15

-- retakes: everyone who FAILED a level-3 course in Spring 2026 retakes it in Fall 2026 (section A)
INSERT #Plan (StudentId, TermId, CourseId, SecNo, Lvl, IsRetake, BaseScore)
SELECT StudentId, 6, CourseId, 1, Lvl, 1,
       55 + ABS(CHECKSUM(StudentId, CourseId, 6)) % 41
FROM #Plan
WHERE TermId = 5 AND Lvl = 3 AND BaseScore < 40;

/* ---------- 6. sections (3 per course-term, 1 for retake-only) ---------- */
-- r  = running index of the section inside its term  -> unique (day, slot, room) per term
-- dr = running index inside term+dept (<= 19)          -> unique faculty per term, no faculty clash
;WITH cs AS (
    SELECT DISTINCT p.TermId, p.CourseId, p.SecNo, c.DepartmentId
    FROM #Plan p JOIN dbo.Courses c ON c.CourseId = p.CourseId
), rk AS (
    SELECT *,
           ROW_NUMBER() OVER (PARTITION BY TermId               ORDER BY CourseId, SecNo) - 1 AS r,
           ROW_NUMBER() OVER (PARTITION BY TermId, DepartmentId ORDER BY CourseId, SecNo) - 1 AS dr
    FROM cs
), sl AS (
    SELECT *, CAST(CHOOSE(r % 6 + 1, '08:00','09:30','11:00','13:00','14:30','16:00') AS TIME(0)) AS St
    FROM rk
)
INSERT dbo.ClassSections (CourseId, TermId, FacultyId, SectionCode, Capacity, RoomCode, DayOfWeek, StartTime, EndTime)
SELECT CourseId, TermId,
       (DepartmentId - 1) * 20 + 1 + dr,
       CHAR(64 + SecNo),
       50,
       CONCAT('LH-', 101 + r / 30),
       (r % 30) / 6 + 1,
       St,
       DATEADD(MINUTE, 90, St)
FROM sl;

/* ---------- 7. enrolments (grades come straight from BaseScore) ---------- */
INSERT dbo.Enrollments (StudentId, SectionId, Status, FinalScore, LetterGrade, GradePoint, EnrolledAt)
SELECT p.StudentId, cs.SectionId, st.Status,
       CASE WHEN p.TermId < 6 THEN CAST(p.BaseScore AS DECIMAL(5,2)) END,
       CASE WHEN p.TermId < 6 THEN g.LetterGrade END,
       CASE WHEN p.TermId < 6 THEN g.GradePoint  END,
       CAST(DATEADD(DAY, -14, t.StartDate) AS DATETIME2)
FROM #Plan p
JOIN dbo.Terms t         ON t.TermId = p.TermId
JOIN dbo.ClassSections cs ON cs.CourseId = p.CourseId AND cs.TermId = p.TermId
                         AND cs.SectionCode = CHAR(64 + p.SecNo)
CROSS APPLY (SELECT TOP (1) gs.LetterGrade, gs.GradePoint
             FROM dbo.GradeScale gs WHERE p.BaseScore >= gs.MinScore
             ORDER BY gs.MinScore DESC) g
CROSS APPLY (SELECT Status = CASE
                 WHEN p.TermId = 6 AND p.IsRetake = 0 AND p.StudentId % 50 = 0 AND p.CourseId % 2 = 0 THEN 'Dropped'
                 WHEN p.TermId = 6      THEN 'Enrolled'
                 WHEN g.GradePoint = 0  THEN 'Failed'
                 ELSE 'Completed' END) st;

-- working set for child tables (skip dropped)
SELECT e.EnrollmentId, e.StudentId, cs.TermId, cs.DayOfWeek, p.BaseScore
INTO #E
FROM dbo.Enrollments e
JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId
JOIN #Plan p ON p.StudentId = e.StudentId AND p.CourseId = cs.CourseId AND p.TermId = cs.TermId
WHERE e.Status <> 'Dropped';

/* ---------- 8. assessment scores ---------- */
-- Midterm gets +d, Lab gets -d (equal weights) so the weighted total equals BaseScore exactly.
-- Finished terms: all 4 components.  Fall 2026 (in progress): Midterm + Lab only.
INSERT dbo.AssessmentScores (EnrollmentId, Component, MarksObtained, MaxMarks)
SELECT e.EnrollmentId, w.Component,
       CAST(ROUND(w.MaxMarks * pc.Pct / 100.0, 2) AS DECIMAL(5,2)),
       w.MaxMarks
FROM #E e
CROSS JOIN dbo.GradeWeights w
CROSS APPLY (SELECT D = CASE WHEN e.BaseScore + 4 > 100 THEN 0
                             ELSE ABS(CHECKSUM(e.EnrollmentId, 'd')) % 9 - 4 END) dd
CROSS APPLY (SELECT Pct = e.BaseScore + CASE w.Component WHEN 'Midterm' THEN dd.D
                                                         WHEN 'Lab'     THEN -dd.D
                                                         ELSE 0 END) pc
WHERE e.TermId < 6 OR w.Component IN ('Midterm','Lab');

/* ---------- 9. attendance: 12 weekly sessions per enrolment ---------- */
-- 1 in 13 students is chronically low (50-62% present rate) -> ends up under 70%
-- Present/Late count as attended; Excused is excluded from the denominator.
INSERT dbo.AttendanceRecords (EnrollmentId, SessionDate, Status)
SELECT e.EnrollmentId,
       DATEADD(DAY, 7 * w.n + e.DayOfWeek - 1, t.StartDate),
       CASE WHEN u.V < r.Rate THEN CASE WHEN u.V % 11 = 0 THEN 'L' ELSE 'P' END
            WHEN u.V % 5 = 0   THEN 'E'
            ELSE 'A' END
FROM #E e
JOIN dbo.Terms t ON t.TermId = e.TermId
CROSS JOIN (SELECT n - 1 AS n FROM #Nums WHERE n <= 12) w
CROSS APPLY (SELECT Rate = CASE WHEN e.StudentId % 13 = 0
                                THEN 50 + ABS(CHECKSUM(e.StudentId, 'rate')) % 13
                                ELSE 78 + ABS(CHECKSUM(e.StudentId, 'rate')) % 21 END) r
CROSS APPLY (SELECT V = ABS(CHECKSUM(e.EnrollmentId, w.n)) % 100) u;

/* ---------- 10. fee accounts ---------- */
INSERT dbo.FeeAccounts (StudentId, TermId, AmountDue, AmountPaid)
SELECT x.StudentId, x.TermId, x.Due,
       CASE WHEN x.TermId = 5 AND x.StudentId % 23 = 0 THEN x.Due * 0.75   -- old dues -> registration hold
            WHEN x.TermId = 6 AND x.StudentId % 7  = 0 THEN x.Due * 0.50   -- current-term part payment
            ELSE x.Due END
FROM (SELECT DISTINCT StudentId, TermId,
             CAST(40000 + 2500 * (StudentId % 3) AS DECIMAL(10,2)) AS Due
      FROM #Plan) x;

COMMIT TRANSACTION;
GO

/* =====================================================================
   Verification - every "bad state" count below must be 0
   ===================================================================== */
SELECT 'Departments' AS TableName, COUNT(*) AS RowCnt FROM dbo.Departments UNION ALL
SELECT 'Courses',            COUNT(*) FROM dbo.Courses            UNION ALL
SELECT 'Faculty',            COUNT(*) FROM dbo.Faculty            UNION ALL
SELECT 'Students',           COUNT(*) FROM dbo.Students           UNION ALL
SELECT 'ClassSections',      COUNT(*) FROM dbo.ClassSections      UNION ALL
SELECT 'Enrollments',        COUNT(*) FROM dbo.Enrollments        UNION ALL
SELECT 'AttendanceRecords',  COUNT(*) FROM dbo.AttendanceRecords  UNION ALL
SELECT 'AssessmentScores',   COUNT(*) FROM dbo.AssessmentScores   UNION ALL
SELECT 'FeeAccounts',        COUNT(*) FROM dbo.FeeAccounts;

SELECT 'Over-capacity sections' AS CheckName, COUNT(*) AS BadRows
FROM (SELECT cs.SectionId FROM dbo.ClassSections cs
      JOIN dbo.Enrollments e ON e.SectionId = cs.SectionId AND e.Status <> 'Dropped'
      GROUP BY cs.SectionId, cs.Capacity HAVING COUNT(*) > cs.Capacity) x
UNION ALL
SELECT 'Prerequisite violations', COUNT(*)
FROM dbo.Enrollments e
JOIN dbo.ClassSections cs ON cs.SectionId = e.SectionId
JOIN dbo.CoursePrerequisites cp ON cp.CourseId = cs.CourseId
WHERE e.Status <> 'Dropped'
  AND NOT EXISTS (SELECT 1 FROM dbo.Enrollments e2
                  JOIN dbo.ClassSections s2 ON s2.SectionId = e2.SectionId
                  WHERE e2.StudentId = e.StudentId AND s2.CourseId = cp.PrereqCourseId
                    AND e2.Status = 'Completed' AND s2.TermId < cs.TermId)
UNION ALL
SELECT 'FinalScore <> weighted components', COUNT(*)
FROM dbo.Enrollments e
JOIN (SELECT a.EnrollmentId, SUM(a.MarksObtained / a.MaxMarks * w.WeightPct) AS Calc
      FROM dbo.AssessmentScores a JOIN dbo.GradeWeights w ON w.Component = a.Component
      GROUP BY a.EnrollmentId) x ON x.EnrollmentId = e.EnrollmentId
WHERE e.Status IN ('Completed','Failed') AND ABS(x.Calc - e.FinalScore) > 0.05;

-- sanity: how many failed / retaking / low-attendance students did we plant?
SELECT SUM(CASE WHEN Status = 'Failed' THEN 1 ELSE 0 END) AS FailedAttempts FROM dbo.Enrollments;
