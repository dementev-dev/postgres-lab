# Авторские эталонные решения (только ветка maintainer)

Эта папка живет **только в ветке `maintainer`** и не должна сливаться в `main`.

## Как обновлять и проверять задачи

1. Все изменения карточек, инфраструктуры и документации вносятся в ветку `main` (или в PR в `main`).
2. В ветке `maintainer` подтяните свежий `main`:

```bash
git checkout maintainer
git merge main
```

3. Запустите полную автопроверку всех карточек и эталонных SQL-решений в контейнере PostgreSQL 17:

```bash
make up
python3 ./scripts/verify_tasks.py
```

4. При добавлении нового модуля положите эталонные запросы в `project/solutions/solutions_0X.sql` (с маркерами `-- TASK 0X-01` .. `-- TASK 0X-12`) и заполните блоки `Ожидаемый результат` в карточках реальным выводом `psql`:

```bash
python3 ./scripts/verify_tasks.py --update
```

После этого перенесите обновленные карточки задач в `main`, а файл `solutions_0X.sql` оставьте в `maintainer`.
