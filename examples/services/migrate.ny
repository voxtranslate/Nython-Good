# nython: python
# examples/services/migrate.ny - the oneshot of webstack.toml: prepares data/schema.txt.
import os
os.makedirs("data", exist_ok=True)
with open("data/schema.txt", "w") as f:
    f.write("version 1\n")
print("migrated: data/schema.txt written")
