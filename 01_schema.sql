/* =====================================================================
   01_schema.sql  -  UniversityOpsDB : schema, constraints, reference data
   Run order: 01 -> 02 -> (baseline tests) -> 03 -> 04 -> 05
   Re-runnable: drops and recreates all tables.
   Target: SQL Server 2016+ (Express is fine)
   ===================================================================== */
USE master;
GO
IF DB_ID(N'UniversityOpsDB') IS NULL CREATE DATABASE UniversityOpsDB;
GO
USE UniversityOpsDB;
GO

/* ---------- drop in reverse dependency order ---------- */
DROP TABLE IF EXISTS dbo.EnrollmentAudit;
DROP TABLE IF EXISTS dbo.AssessmentScores;
DROP TABLE IF EXISTS dbo.AttendanceRecords;
DROP TABLE IF EXISTS dbo.Enrollments;
DROP TABLE IF EXISTS dbo.FeeAccounts;
DROP TABLE IF EXISTS dbo.ClassSections;
DROP TABLE IF EXISTS dbo.Students;
DROP TABLE IF EXISTS dbo.Faculty;
DROP TABLE IF EXISTS dbo.CoursePrerequisites;
DROP TABLE IF EXISTS dbo.Courses;
DROP TABLE IF EXISTS dbo.Programs;
DROP TABLE IF EXISTS dbo.Terms;
DROP TABLE IF EXISTS dbo.Departments;
DROP TABLE IF EXISTS dbo.GradeWeights;
DROP TABLE IF EXISTS dbo.GradeScale;
DROP TABLE IF EXISTS dbo.StandingRules;
GO

/* ---------- reference tables ---------- */
CREATE TABLE dbo.GradeScale (               -- 10-point scale (CGPA out of 10)
    MinScore    DECIMAL(5,2) NOT NULL CONSTRAINT PK_GradeScale PRIMARY KEY,
    LetterGrade VARCHAR(2)   NOT NULL,
    GradePoint  DECIMAL(4,2) NOT NULL,
    CONSTRAINT CK_GradeScale_Min CHECK (MinScore BETWEEN 0 AND 100),
    CONSTRAINT CK_GradeScale_GP  CHECK (GradePoint BETWEEN 0 AND 10)
);
INSERT dbo.GradeScale (MinScore, LetterGrade, GradePoint) VALUES
 (90,'O',10),(80,'A+',9),(70,'A',8),(60,'B+',7),(50,'B',6),(40,'C',5),(0,'F',0);

CREATE TABLE dbo.GradeWeights (             -- weights must sum to 100
    Component VARCHAR(20) NOT NULL CONSTRAINT PK_GradeWeights PRIMARY KEY,
    WeightPct DECIMAL(5,2) NOT NULL,
    MaxMarks  DECIMAL(5,2) NOT NULL,
    CONSTRAINT CK_GradeWeights_W CHECK (WeightPct > 0 AND WeightPct <= 100),
    CONSTRAINT CK_GradeWeights_M CHECK (MaxMarks > 0)
);
INSERT dbo.GradeWeights (Component, WeightPct, MaxMarks) VALUES
 ('Midterm',20,20),('Lab',20,20),('Project',20,20),('Final',40,40);

CREATE TABLE dbo.StandingRules (            -- policy as data: change a row, not code
    MinCGPA  DECIMAL(4,2) NOT NULL CONSTRAINT PK_StandingRules PRIMARY KEY,
    Standing VARCHAR(20)  NOT NULL,
    CONSTRAINT CK_StandingRules_CGPA CHECK (MinCGPA BETWEEN 0 AND 10)
);
INSERT dbo.StandingRules (MinCGPA, Standing) VALUES
 (6.00,'Good Standing'),(5.00,'Academic Warning'),(0.00,'Probation');   -- 5.0 = assumed minimum CGPA; edit to match your university

/* ---------- academic structure ---------- */
CREATE TABLE dbo.Departments (
    DepartmentId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Departments PRIMARY KEY,
    DeptCode     VARCHAR(10)   NOT NULL CONSTRAINT UQ_Departments_Code UNIQUE,
    DeptName     NVARCHAR(100) NOT NULL CONSTRAINT UQ_Departments_Name UNIQUE,
    CreatedAt    DATETIME2     NOT NULL CONSTRAINT DF_Departments_CreatedAt DEFAULT SYSUTCDATETIME()
);

CREATE TABLE dbo.Programs (
    ProgramId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Programs PRIMARY KEY,
    DepartmentId  INT           NOT NULL CONSTRAINT FK_Programs_Dept REFERENCES dbo.Departments(DepartmentId),
    ProgramName   NVARCHAR(120) NOT NULL,
    DegreeLevel   VARCHAR(10)   NOT NULL,
    DurationTerms TINYINT       NOT NULL,
    CreatedAt     DATETIME2     NOT NULL CONSTRAINT DF_Programs_CreatedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_Programs_Name UNIQUE (ProgramName),
    CONSTRAINT CK_Programs_Level CHECK (DegreeLevel IN ('BTech','MTech','BSc','MSc','MBA','PhD')),
    CONSTRAINT CK_Programs_Duration CHECK (DurationTerms > 0)
);

CREATE TABLE dbo.Terms (
    TermId    INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Terms PRIMARY KEY,
    TermName  VARCHAR(30) NOT NULL CONSTRAINT UQ_Terms_Name UNIQUE,
    StartDate DATE        NOT NULL,
    EndDate   DATE        NOT NULL,
    IsCurrent BIT         NOT NULL CONSTRAINT DF_Terms_IsCurrent DEFAULT 0,
    CONSTRAINT CK_Terms_Dates CHECK (EndDate > StartDate)
);
-- at most one current term
CREATE UNIQUE INDEX UX_Terms_OneCurrent ON dbo.Terms(IsCurrent) WHERE IsCurrent = 1;

CREATE TABLE dbo.Courses (
    CourseId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Courses PRIMARY KEY,
    CourseCode   VARCHAR(12)   NOT NULL CONSTRAINT UQ_Courses_Code UNIQUE,
    Title        NVARCHAR(150) NOT NULL,
    DepartmentId INT           NOT NULL CONSTRAINT FK_Courses_Dept REFERENCES dbo.Departments(DepartmentId),
    Credits      TINYINT       NOT NULL,
    CourseType   VARCHAR(10)   NOT NULL,
    CreatedAt    DATETIME2     NOT NULL CONSTRAINT DF_Courses_CreatedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_Courses_Credits CHECK (Credits BETWEEN 1 AND 6),
    CONSTRAINT CK_Courses_Type CHECK (CourseType IN ('Core','Elective','Lab'))
);

CREATE TABLE dbo.CoursePrerequisites (      -- self-referencing many-to-many
    CourseId       INT NOT NULL CONSTRAINT FK_Prereq_Course REFERENCES dbo.Courses(CourseId),
    PrereqCourseId INT NOT NULL CONSTRAINT FK_Prereq_Prereq REFERENCES dbo.Courses(CourseId),
    CONSTRAINT PK_CoursePrerequisites PRIMARY KEY (CourseId, PrereqCourseId),
    CONSTRAINT CK_Prereq_NotSelf CHECK (CourseId <> PrereqCourseId)
);

/* ---------- people ---------- */
CREATE TABLE dbo.Faculty (
    FacultyId    INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Faculty PRIMARY KEY,
    EmployeeCode VARCHAR(12)   NOT NULL CONSTRAINT UQ_Faculty_Code UNIQUE,
    FullName     NVARCHAR(100) NOT NULL,
    Email        VARCHAR(150)  NOT NULL CONSTRAINT UQ_Faculty_Email UNIQUE,
    DepartmentId INT           NOT NULL CONSTRAINT FK_Faculty_Dept REFERENCES dbo.Departments(DepartmentId),
    Designation  VARCHAR(25)   NOT NULL,
    CreatedAt    DATETIME2     NOT NULL CONSTRAINT DF_Faculty_CreatedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_Faculty_Designation CHECK (Designation IN ('Professor','Associate Professor','Assistant Professor','Lecturer'))
);

CREATE TABLE dbo.Students (
    StudentId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Students PRIMARY KEY,
    RollNo        VARCHAR(20)   NOT NULL CONSTRAINT UQ_Students_Roll UNIQUE,
    FullName      NVARCHAR(100) NOT NULL,
    Email         VARCHAR(150)  NOT NULL CONSTRAINT UQ_Students_Email UNIQUE,
    ProgramId     INT           NOT NULL CONSTRAINT FK_Students_Program REFERENCES dbo.Programs(ProgramId),
    AdmissionYear SMALLINT      NOT NULL,
    Status        VARCHAR(12)   NOT NULL CONSTRAINT DF_Students_Status DEFAULT 'Active',
    CreatedAt     DATETIME2     NOT NULL CONSTRAINT DF_Students_CreatedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_Students_Year CHECK (AdmissionYear BETWEEN 2000 AND 2100),
    CONSTRAINT CK_Students_Status CHECK (Status IN ('Active','Suspended','Withdrawn','Graduated'))
);

/* ---------- timetable ---------- */
CREATE TABLE dbo.ClassSections (
    SectionId   INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_ClassSections PRIMARY KEY,
    CourseId    INT        NOT NULL CONSTRAINT FK_Sections_Course  REFERENCES dbo.Courses(CourseId),
    TermId      INT        NOT NULL CONSTRAINT FK_Sections_Term    REFERENCES dbo.Terms(TermId),
    FacultyId   INT        NOT NULL CONSTRAINT FK_Sections_Faculty REFERENCES dbo.Faculty(FacultyId),
    SectionCode VARCHAR(5) NOT NULL,
    Capacity    SMALLINT   NOT NULL,
    RoomCode    VARCHAR(10) NOT NULL,
    DayOfWeek   TINYINT    NOT NULL,           -- 1 = Monday ... 7 = Sunday
    StartTime   TIME(0)    NOT NULL,
    EndTime     TIME(0)    NOT NULL,
    CreatedAt   DATETIME2  NOT NULL CONSTRAINT DF_Sections_CreatedAt DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_Sections_Course_Term_Code UNIQUE (CourseId, TermId, SectionCode),
    CONSTRAINT CK_Sections_Capacity CHECK (Capacity > 0),
    CONSTRAINT CK_Sections_Day CHECK (DayOfWeek BETWEEN 1 AND 7),
    CONSTRAINT CK_Sections_Time CHECK (EndTime > StartTime)
);
-- DB-level guard against exact-slot double booking (partial overlaps are caught by usp_CreateSection)
CREATE UNIQUE INDEX UX_Sections_Room_Slot    ON dbo.ClassSections(TermId, RoomCode,  DayOfWeek, StartTime);
CREATE UNIQUE INDEX UX_Sections_Faculty_Slot ON dbo.ClassSections(TermId, FacultyId, DayOfWeek, StartTime);

/* ---------- transactional tables ---------- */
CREATE TABLE dbo.Enrollments (
    EnrollmentId BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Enrollments PRIMARY KEY,
    StudentId    INT        NOT NULL CONSTRAINT FK_Enr_Student REFERENCES dbo.Students(StudentId),
    SectionId    INT        NOT NULL CONSTRAINT FK_Enr_Section REFERENCES dbo.ClassSections(SectionId),
    Status       VARCHAR(10) NOT NULL CONSTRAINT DF_Enr_Status DEFAULT 'Enrolled',
    FinalScore   DECIMAL(5,2) NULL,
    LetterGrade  VARCHAR(2)   NULL,
    GradePoint   DECIMAL(4,2) NULL,
    EnrolledAt   DATETIME2   NOT NULL CONSTRAINT DF_Enr_At DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_Enrollments_Student_Section UNIQUE (StudentId, SectionId),
    CONSTRAINT CK_Enr_Status CHECK (Status IN ('Enrolled','Dropped','Completed','Failed')),
    CONSTRAINT CK_Enr_Score  CHECK (FinalScore BETWEEN 0 AND 100),
    CONSTRAINT CK_Enr_GP     CHECK (GradePoint BETWEEN 0 AND 10),
    -- state rule: a finished enrollment must carry a full grade
    CONSTRAINT CK_Enr_FinalState CHECK (
        Status IN ('Enrolled','Dropped')
        OR (FinalScore IS NOT NULL AND GradePoint IS NOT NULL AND LetterGrade IS NOT NULL))
);

CREATE TABLE dbo.AttendanceRecords (
    AttendanceId BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Attendance PRIMARY KEY,
    EnrollmentId BIGINT  NOT NULL CONSTRAINT FK_Att_Enr REFERENCES dbo.Enrollments(EnrollmentId),
    SessionDate  DATE    NOT NULL,
    Status       CHAR(1) NOT NULL,            -- P present, A absent, E excused, L late
    CreatedAt    DATETIME2 NOT NULL CONSTRAINT DF_Att_At DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_Attendance_Enr_Date UNIQUE (EnrollmentId, SessionDate),
    CONSTRAINT CK_Att_Status CHECK (Status IN ('P','A','E','L'))
);

CREATE TABLE dbo.AssessmentScores (
    ScoreId       BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Scores PRIMARY KEY,
    EnrollmentId  BIGINT       NOT NULL CONSTRAINT FK_Score_Enr  REFERENCES dbo.Enrollments(EnrollmentId),
    Component     VARCHAR(20)  NOT NULL CONSTRAINT FK_Score_Comp REFERENCES dbo.GradeWeights(Component),
    MarksObtained DECIMAL(5,2) NOT NULL,
    MaxMarks      DECIMAL(5,2) NOT NULL,
    CreatedAt     DATETIME2    NOT NULL CONSTRAINT DF_Score_At DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_Scores_Enr_Comp UNIQUE (EnrollmentId, Component),
    CONSTRAINT CK_Scores_Marks CHECK (MaxMarks > 0 AND MarksObtained >= 0 AND MarksObtained <= MaxMarks)
);

CREATE TABLE dbo.FeeAccounts (
    FeeAccountId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_FeeAccounts PRIMARY KEY,
    StudentId    INT           NOT NULL CONSTRAINT FK_Fee_Student REFERENCES dbo.Students(StudentId),
    TermId       INT           NOT NULL CONSTRAINT FK_Fee_Term    REFERENCES dbo.Terms(TermId),
    AmountDue    DECIMAL(10,2) NOT NULL,
    AmountPaid   DECIMAL(10,2) NOT NULL CONSTRAINT DF_Fee_Paid DEFAULT 0,
    Outstanding  AS (AmountDue - AmountPaid) PERSISTED,
    CreatedAt    DATETIME2     NOT NULL CONSTRAINT DF_Fee_At DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_Fee_Student_Term UNIQUE (StudentId, TermId),
    CONSTRAINT CK_Fee_Amounts CHECK (AmountDue >= 0 AND AmountPaid >= 0 AND AmountPaid <= AmountDue)
);

CREATE TABLE dbo.EnrollmentAudit (          -- no FKs on purpose: audit rows must outlive their subjects
    AuditId      BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EnrollmentAudit PRIMARY KEY,
    EnrollmentId BIGINT      NOT NULL,
    OldStatus    VARCHAR(10) NULL,
    NewStatus    VARCHAR(10) NOT NULL,
    ChangedAt    DATETIME2   NOT NULL CONSTRAINT DF_Audit_At DEFAULT SYSUTCDATETIME(),
    ChangedBy    SYSNAME     NOT NULL CONSTRAINT DF_Audit_By DEFAULT SUSER_SNAME()
);
GO

/* ---------- audit trigger: logs every Enrollments.Status change ---------- */
CREATE OR ALTER TRIGGER dbo.trg_Enrollments_StatusAudit
ON dbo.Enrollments AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(Status) RETURN;
    INSERT dbo.EnrollmentAudit (EnrollmentId, OldStatus, NewStatus)
    SELECT i.EnrollmentId, d.Status, i.Status
    FROM inserted i
    JOIN deleted  d ON d.EnrollmentId = i.EnrollmentId
    WHERE d.Status <> i.Status;
END;
GO

SELECT name AS TableCreated FROM sys.tables ORDER BY name;
