import sqlite3
import sys
from pathlib import Path

def query_topology():
    db_path = Path(__file__).resolve().parent / "pedal_schematics.db"
    if not db_path.exists():
        print("Database not found. Please run build_database.py first.")
        return
        
    conn = sqlite3.connect(db_path)
    cursor = conn.cursor()
    
    print("--- Patent Infringement Research Query Tool ---")
    print("Example Query: Find pedals where a Diode (clipping) shares a signal net with an OpAmp")
    
    # Supply and bias rails are left out: sharing one does not make two parts a clipping stage.
    query = """
    SELECT s.name, c1.name, c2.name, p1.net, p1.pin, p2.pin
    FROM net_pins p1
    JOIN net_pins p2 ON p2.schematic_id = p1.schematic_id AND p2.net = p1.net
    JOIN components c1 ON c1.schematic_id = p1.schematic_id AND c1.name = p1.ref
    JOIN components c2 ON c2.schematic_id = p2.schematic_id AND c2.name = p2.ref
    JOIN schematics s ON s.id = p1.schematic_id
    WHERE lower(c1.type) IN ('opamp', 'ic')
      AND lower(c2.type) IN ('diode', 'led', 'zener')
      AND upper(p1.net) NOT IN ('GND', '0', '9V', '+9V', 'VCC', 'VDD', 'VEE', 'V+', 'V-', 'VB', 'VREF')
    GROUP BY s.id, c1.name, c2.name
    LIMIT 10;
    """
    if not cursor.execute("SELECT 1 FROM sqlite_master WHERE name = 'net_pins'").fetchone():
        conn.close()
        sys.exit("error: this database is from an older version; run build_database.py again")

    results = cursor.execute(query).fetchall()
    if not results:
        print("No matching topologies found.")
    else:
        print(f"Found {len(results)} matching connections:")
        for name, opamp, diode, net, pin1, pin2 in results:
            print(f"Schematic: {name}")
            print(f"  Connection: {opamp}.{pin1} <-> {diode}.{pin2} (net {net})")
            print("-" * 40)

    print("\nExample Query 2: List the most common components used across all pedals")
    query2 = """
    SELECT type, COUNT(*) as count 
    FROM components 
    WHERE type != '' 
    GROUP BY type 
    ORDER BY count DESC 
    LIMIT 5;
    """
    cursor.execute(query2)
    print(cursor.fetchall())
    
    conn.close()

if __name__ == "__main__":
    query_topology()
