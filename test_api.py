import requests
import time
import json

def test_flood_api():
    url = "http://127.0.0.1:8000/predict_flood_map"
    
    # Dummy weather data to test the XGBoost model
    payload = {
        "rainfall_mm": 45.0,
        "tide_value": 2850.0,
        "river_level_m": 13.5
    }

    print("Sending request to FastAPI Backend...")
    start_time = time.time()
    
    try:
        response = requests.post(url, json=payload)
        response.raise_for_status() # Check for HTTP errors
        
        end_time = time.time()
        data = response.json()
        
        # Save the massive payload to a file instead of crashing the console
        with open("test_output.json", "w") as f:
            json.dump(data, f)
            
        print(f"SUCCESS! Status Code: {response.status_code}")
        print(f"Time taken to run ML & PostGIS: {end_time - start_time:.3f} seconds")
        print(f"City-Wide Base Hazard Level: {data['base_hazard']}")
        print(f"Total Street Segments Processed: {len(data['street_segments'])}")
        print("Data successfully saved to 'test_output.json'.")
        
    except Exception as e:
        print(f"Test Failed: {e}")

if __name__ == "__main__":
    test_flood_api()