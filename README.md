# Library Management System

A MySQL database that tracks a library's books, members, loans and fines. It is
written entirely in SQL: the tables, the rules, the reports and the tests.

```mermaid
erDiagram
    books ||--|{ book_authors : has
    authors ||--|{ book_authors : wrote
    books ||--o{ copies : has
    copies ||--o{ loans : "is lent in"
    members ||--o{ loans : borrows
    loans ||--o| fines : "may lead to"
```

## Features

- **Books:** several authors for each book, several copies, and a check for
  mistyped ISBNs.
- **Members:** contact details, loan history and unpaid fines.
- **Loans:** borrow, renew and return. Late returns get a fine automatically.
- **Reports:** books on the shelf, current and overdue loans, members, and the
  most popular books.

## Rules

A member can't borrow when they have 3 books out, an overdue book or an unpaid
fine. Loans last 14 days, can be renewed once, and cost Rs 10 for each day late.
These numbers are in the `settings` table and can be changed.

## Set it up

Requires MySQL 8.4. In this folder, run:

```bash
mysql -u root -p -e "CREATE DATABASE library"
mysql -u root -p library -e "source library.sql"
mysql -u root -p library -e "source sample_data.sql"
```

The last line is optional and adds example books and made-up members.

For daily work, make a librarian account in MySQL. It can look at everything but
can change data only through the procedures, so it can't skip the rules:

```sql
CREATE USER 'librarian'@'localhost' IDENTIFIED BY 'choose-a-password';
GRANT SELECT, EXECUTE ON library.* TO 'librarian'@'localhost';
```

## Use it

Open the library with `mysql -u librarian -p library`, then:

| Task | Command |
| --- | --- |
| Find a book | `CALL search_books('orwell');` |
| Add a book with 2 copies | `CALL add_book('978-0-13-235088-4', 'Clean Code', '["Robert C. Martin"]', 'Computing', 2008, 2);` |
| Add 3 copies of book 1 | `CALL add_copies(1, 3);` |
| Remove a lost or damaged copy | `CALL withdraw_copy(2);` |
| Add a member | `CALL add_member('Sara Ali', 'sara@example.com', '0300 5550199');` |
| Lend copy 7 to member 1 | `CALL borrow_copy(1, 7);` |
| Renew or return a copy | `CALL renew_copy(7);` or `CALL return_copy(7);` |
| Pay the fine for loan 2 | `CALL pay_fine(2);` |
| Close a membership | `CALL close_membership(3);` |
| See a report | `SELECT * FROM overdue_loans;` |

The other reports are `book_list`, `current_loans`, `member_list` and
`popular_books`. With the example data:

```text
mysql> SELECT copy, title, member, days_late, fine_so_far FROM current_loans;
+------+----------------------------+-------------+-----------+-------------+
| copy | title                      | member      | days_late | fine_so_far |
+------+----------------------------+-------------+-----------+-------------+
|    1 | Clean Code                 | Ayesha Khan |         0 |        0.00 |
|    5 | Introduction to Algorithms | Ayesha Khan |         0 |        0.00 |
|    3 | Design Patterns            | Hassan Raza |         6 |       60.00 |
+------+----------------------------+-------------+-----------+-------------+

mysql> CALL borrow_copy(2, 6);
ERROR 1644 (45000): This member has a fine to pay first.
```

## How it works

- Each change is a **stored procedure** that checks the rules, then saves
  everything or nothing in one **transaction**.
- Borrowing **locks** the member and the copy, so two librarians can't lend the
  same copy at once. A unique column in `loans` guarantees it as well.
- Reports are **views**. Numbers such as copies on the shelf are always counted,
  never stored, so they can't become wrong.
- **Foreign keys** and `CHECK` rules protect the data even from direct changes.

## Tests

The tests need their own empty database, whose name ends in `_test`:

```bash
mysql -u root -p -e "CREATE DATABASE library_test"
mysql -u root -p library_test -e "source library.sql"
mysql -u root -p library_test -e "source tests/test_library.sql"
```

There are 41 checks of the rules, dates, fines and reports. They stop with an
error at the first failure. Delete the database with
`DROP DATABASE library_test;` before running them again.

These were also tried by hand on MySQL 8.4 on Windows:

- 8 members borrowed the same copy at the same moment: only one succeeded.
- One member borrowed 8 copies at the same moment: only the allowed 3 succeeded.
- The librarian account could borrow through a procedure, but was refused when
  changing or deleting rows directly.

## Limitations

- There is no graphical screen. It is used from the MySQL command line.
- Books can't be reserved while they are out.
- A lost book has to be returned first, then withdrawn. No charge is made for it.
- Changing the fine per day also affects books that are already out.

## License

[MIT](LICENSE)
